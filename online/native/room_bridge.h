#pragma once

#include <array>
#include <charconv>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <netinet/in.h>
#include <optional>
#include <string_view>
#include <sys/socket.h>
#include <sys/uio.h>

namespace grfs::room {
inline constexpr uint32_t kVirtualNetwork = 0x0AFD0100; // 10.253.1.0/24, guest only.
inline constexpr uint8_t kMaxSlot = 253;
inline constexpr size_t kCookieSize = 16;
inline constexpr size_t kHeaderSize = kCookieSize + 4;
inline constexpr size_t kMaxPayload = 8192;
enum Message : uint8_t { kRegister = 1, kSend = 2, kReceive = 3 };

struct Endpoint {
  uint8_t slot;
  uint16_t udp_port;
  std::array<uint8_t, kCookieSize> cookie;
};

inline unsigned EnvNumber(const char* name) {
  const char* value = std::getenv(name);
  if (!value) return 0;
  const auto end = value + std::strlen(value);
  unsigned number = 0;
  const auto parsed = std::from_chars(value, end, number);
  return parsed.ec == std::errc{} && parsed.ptr == end ? number : 0;
}

inline std::optional<Endpoint> Parse(unsigned slot, unsigned port, const char* cookie) {
  if (!slot || slot > kMaxSlot || !port || port > UINT16_MAX ||
      !cookie || std::strlen(cookie) != kCookieSize * 2) return {};
  Endpoint result{static_cast<uint8_t>(slot), static_cast<uint16_t>(port), {}};
  for (size_t i = 0; i < result.cookie.size(); ++i) {
    const char* from = cookie + i * 2;
    unsigned byte = 0;
    const auto parsed = std::from_chars(from, from + 2, byte, 16);
    if (parsed.ec != std::errc{} || parsed.ptr != from + 2) return {};
    result.cookie[i] = static_cast<uint8_t>(byte);
  }
  return result;
}

inline std::mutex endpoint_lock;
inline std::optional<Endpoint> endpoint = Parse(EnvNumber("GRFS_PVP_RELAY_SLOT"),
    EnvNumber("GRFS_PVP_RELAY_PORT"), std::getenv("GRFS_PVP_RELAY_COOKIE"));

inline std::optional<Endpoint> Active() {
  std::lock_guard lock(endpoint_lock);
  return endpoint;
}

inline void SetEndpoint(std::optional<Endpoint> value) {
  std::lock_guard lock(endpoint_lock);
  endpoint = value;
}

inline bool IsVirtualAddress(uint32_t ip) {
  const auto slot = static_cast<uint8_t>(ip);
  return (ip & 0xffffff00) == kVirtualNetwork && slot >= 1 && slot <= kMaxSlot;
}

struct SocketBinding {
  int fd = -1;
  uint16_t local_port = 0;
};
inline std::array<SocketBinding, 2> bindings;
inline std::mutex bindings_lock;
inline std::array<uint8_t, kMaxPayload> pending_discovery{};
inline size_t pending_discovery_size = 0;

inline void SaveDiscovery(const void* payload, size_t size) {
  if (!size || size > pending_discovery.size()) return;
  std::lock_guard lock(bindings_lock);
  std::memcpy(pending_discovery.data(), payload, size);
  pending_discovery_size = size;
}

inline uint16_t NativePort(int fd) {
  sockaddr_in name{};
  socklen_t len = sizeof(name);
  return getsockname(fd, reinterpret_cast<sockaddr*>(&name), &len) == 0 &&
         name.sin_family == AF_INET ? ntohs(name.sin_port) : 0;
}

inline uint16_t GamePort(int fd) {
  if (fd < 0) return 0;
  const auto port = NativePort(fd);
  if (!port) return 0;
  std::lock_guard lock(bindings_lock);
  for (size_t i = 0; i < bindings.size(); ++i) {
    if (bindings[i].fd == fd && bindings[i].local_port == port) return 1000 + i;
  }
  return 0;
}

inline sockaddr_in Loopback(uint16_t port) {
  sockaddr_in address{};
  address.sin_len = sizeof(address);
  address.sin_family = AF_INET;
  address.sin_port = htons(port);
  address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  return address;
}

inline ssize_t Send(int fd, Message command, uint8_t destination, uint16_t source_port,
                    uint16_t dest_port, const void* payload, size_t length, int flags) {
  const auto endpoint = Active();
  if (!endpoint) {
    errno = ENOTCONN;
    return -1;
  }
  std::array<uint8_t, kHeaderSize> header{};
  std::memcpy(header.data(), endpoint->cookie.data(), endpoint->cookie.size());
  header[kCookieSize] = command;
  header[kCookieSize+1] = destination;
  header[kCookieSize+2] = static_cast<uint8_t>(source_port - 1000);
  header[kCookieSize+3] = static_cast<uint8_t>(dest_port - 1000);
  iovec vectors[] = {{header.data(), header.size()}, {const_cast<void*>(payload), length}};
  auto to = Loopback(endpoint->udp_port);
  msghdr message{};
  message.msg_name = &to;
  message.msg_namelen = sizeof(to);
  message.msg_iov = vectors;
  message.msg_iovlen = length ? 2 : 1;
  const auto sent = sendmsg(fd, &message, flags);
  return sent < 0 ? sent : sent - static_cast<ssize_t>(header.size());
}

inline int Bind(int fd, uint16_t guest_port) {
  sockaddr_in local = Loopback(guest_port + 30000);
  local.sin_addr.s_addr = htonl(INADDR_ANY);
  if (bind(fd, reinterpret_cast<sockaddr*>(&local), sizeof(local)) < 0) {
    if (errno != EADDRINUSE) return -1;
    local.sin_port = 0;
    if (bind(fd, reinterpret_cast<sockaddr*>(&local), sizeof(local)) < 0) return -1;
  }
  if (Active() && Send(fd, kRegister, 0, guest_port, 1000, nullptr, 0, 0) < 0) return -1;
  std::lock_guard lock(bindings_lock);
  bindings[guest_port - 1000] = {fd, NativePort(fd)};
  return 0;
}

inline bool RegisterBoundSockets() {
  std::lock_guard lock(bindings_lock);
  for (size_t i = 0; i < bindings.size(); ++i) {
    const auto binding = bindings[i];
    if (binding.fd < 0 || NativePort(binding.fd) != binding.local_port) continue;
    if (Send(binding.fd, kRegister, 0, 1000 + i, 1000, nullptr, 0, 0) < 0) return false;
    if (i == 1 && pending_discovery_size) {
      if (Send(binding.fd, kSend, 0, 1001, 1001, pending_discovery.data(),
               pending_discovery_size, 0) < 0) return false;
      pending_discovery_size = 0;
    }
  }
  return true;
}


inline ssize_t Receive(int fd, uint16_t port, void* payload, size_t capacity, int flags,
                       uint32_t& guest_source, uint16_t& guest_port) {
  const auto endpoint = Active();
  if (!endpoint) {
    errno = ENOTCONN;
    return -1;
  }
  std::array<uint8_t, kHeaderSize + kMaxPayload + 1> data;
  sockaddr_in from{};
  socklen_t len = sizeof(from);
  const auto count = recvfrom(fd, data.data(), data.size(), flags,
                              reinterpret_cast<sockaddr*>(&from), &len);
  if (count < 0) return count;
  if (count <= kHeaderSize || count > kHeaderSize + kMaxPayload ||
      from.sin_family != AF_INET || ntohl(from.sin_addr.s_addr) != INADDR_LOOPBACK ||
      ntohs(from.sin_port) != endpoint->udp_port ||
      std::memcmp(data.data(), endpoint->cookie.data(), endpoint->cookie.size()) != 0 ||
      data[kCookieSize] != kReceive || !data[kCookieSize+1] || data[kCookieSize+1] > kMaxSlot ||
      data[kCookieSize+2] > 1 || data[kCookieSize+3] != port - 1000) {
    errno = EWOULDBLOCK;
    return -1;
  }
  const auto size = static_cast<size_t>(count) - kHeaderSize;
  if (size > capacity) {
    errno = EMSGSIZE;
    return -1;
  }
  std::memcpy(payload, data.data() + kHeaderSize, size);
  guest_source = htonl(kVirtualNetwork | data[kCookieSize+1]);
  guest_port = htons(1000 + data[kCookieSize+2]);
  return size;
}
} // namespace grfs::room
