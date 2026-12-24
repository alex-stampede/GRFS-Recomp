#include <array>
#include <atomic>
#include <arpa/inet.h>
#include <bit>
#include <optional>
#include <cstdio>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <ifaddrs.h>
#include <map>
#include <mutex>
#include <net/if.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include <rex/ppc/function.h>
#include <rex/system/kernel_state.h>
#include <rex/system/xsocket.h>
#include <rex/system/xthread.h>

#include "runtime_offsets.h"
#include "room_bridge.h"

namespace {
namespace Room = grfs::room;
using KeyId = std::array<uint8_t, 8>;
using Key = std::array<uint8_t, 16>;
using XnAddress = std::array<uint8_t, 36>;
std::mutex registry_mutex;
std::map<KeyId, Key> keys;
std::map<uint32_t, std::pair<XnAddress, KeyId>> addresses;

// TU3 stores XNetGetTitleXnAddr in both a global and its local peer record.
constexpr uint32_t kTitleAddressCaller = 0x82A3DB60;
constexpr uint32_t kCachedTitleAddress = 0x82F67EC0;
constexpr uint32_t kLocalPeerAddressOffset = 96;
std::mutex title_address_mutex;
uint32_t local_peer_address = 0;
XnAddress cached_title_address{};
std::atomic<bool> refresh_title_address = false;

struct DirectLink {
  uint32_t local;
  uint32_t peer;
};

std::optional<DirectLink> FindDirectLink(const char* value) {
  in_addr target{};
  if (!value || inet_pton(AF_INET, value, &target) != 1) return {};
  const uint32_t peer = ntohl(target.s_addr);
  if (!peer || (peer >> 24) == 127 || peer >= 0xe0000000) return {};

  ifaddrs* interfaces = nullptr;
  if (getifaddrs(&interfaces) != 0) return {};
  std::optional<DirectLink> result;
  int best_prefix = -1;
  bool own_address = false;
  for (const auto* item = interfaces; item; item = item->ifa_next) {
    if (!item->ifa_addr || !item->ifa_netmask || item->ifa_addr->sa_family != AF_INET ||
        (item->ifa_flags & (IFF_UP | IFF_RUNNING | IFF_BROADCAST | IFF_LOOPBACK)) !=
            (IFF_UP | IFF_RUNNING | IFF_BROADCAST)) continue;
    const auto local = ntohl(reinterpret_cast<const sockaddr_in*>(item->ifa_addr)->sin_addr.s_addr);
    const auto mask = ntohl(reinterpret_cast<const sockaddr_in*>(item->ifa_netmask)->sin_addr.s_addr);
    own_address |= local == peer;
    const auto network = local & mask;
    const auto prefix = std::popcount(mask);
    if (prefix <= best_prefix || !mask || (peer & mask) != network ||
        peer == network || peer == (network | ~mask)) continue;
    result = DirectLink{local, peer};
    best_prefix = prefix;
  }
  freeifaddrs(interfaces);
  return own_address ? std::nullopt : result;
}

std::mutex direct_mutex;
std::optional<DirectLink> direct_link = FindDirectLink(std::getenv("GRFS_PVP_DIRECT_PEER"));

std::optional<DirectLink> Direct() {
  std::lock_guard lock(direct_mutex);
  return direct_link;
}

uint32_t AvailableIPv4() {
  ifaddrs* interfaces = nullptr;
  if (getifaddrs(&interfaces) != 0) return 0;
  uint32_t address = 0;
  for (auto* item = interfaces; item; item = item->ifa_next) {
    if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET ||
        (item->ifa_flags & (IFF_UP | IFF_RUNNING | IFF_LOOPBACK)) != (IFF_UP | IFF_RUNNING)) continue;
    address = ntohl(reinterpret_cast<const sockaddr_in*>(item->ifa_addr)->sin_addr.s_addr);
    if (address) break;
  }
  freeifaddrs(interfaces);
  return address;
}

int TestNode() {
  const char* node = std::getenv("GRFS_PVP_TEST_NODE");
  return node && (node[0] == '1' || node[0] == '2') && !node[1] ? node[0] - '0' : 0;
}
bool LoopbackTest() { return TestNode() && std::getenv("GRFS_PVP_LOOPBACK"); }
uint32_t TestAddress(int node) { return INADDR_LOOPBACK + node; }
// Darwin restricts binds below 1024 on a specific local IPv4.
constexpr uint16_t kDirectPortOffset = 30000;
uint16_t DirectPort(uint16_t guest_port) { return guest_port + kDirectPortOffset; }
uint16_t DirectGamePort(uint16_t native_port) {
  return native_port == DirectPort(1000) || native_port == DirectPort(1001) ?
      native_port - kDirectPortOffset : 0;
}
uint16_t TestPort(int node, uint16_t guest_port) { return 31000 + 100 * (node - 1) + guest_port - 1000; }
uint16_t GamePort(uint16_t local_port) {
  for (int node : {1, 2})
    for (uint16_t game : {1000, 1001})
      if (local_port == TestPort(node, game)) return game;
  return local_port;
}

XnAddress MakeAddress(uint32_t ip) {
  XnAddress address{};
  const auto network_ip = htonl(ip);
  std::memcpy(address.data(), &network_ip, sizeof(network_ip));
  if (Direct() || Room::Active()) {
    // Both peers can reconstruct the same locally administered System Link identity.
    address[10] = 0x02;
    address[11] = 0x47;
    std::memcpy(address.data() + 12, &network_ip, sizeof(network_ip));
  } else {
    const std::array<uint8_t, 6> mac{0x02, 0x47, 0x52, 0x46, 0x53,
                                    static_cast<uint8_t>(ip - INADDR_LOOPBACK)};
    std::memcpy(address.data() + 10, mac.data(), mac.size());
  }
  return address;
}

bool IsSessionAddress(uint32_t ip) {
  if (Room::Active()) return Room::IsVirtualAddress(ip);
  if (const auto& link = Direct()) return ip == link->local || ip == link->peer;
  return LoopbackTest() && (ip == TestAddress(1) || ip == TestAddress(2));
}

void RefreshTitleAddress(uint8_t* base) {
  if (!refresh_title_address.load(std::memory_order_acquire)) return;
  std::lock_guard lock(title_address_mutex);
  if (!local_peer_address || !refresh_title_address.exchange(false)) return;
  if (std::memcmp(base + kCachedTitleAddress, cached_title_address.data(),
                  cached_title_address.size()) != 0) return;
  uint32_t ip = 0;
  if (const auto room = Room::Active()) ip = Room::kVirtualNetwork | room->slot;
  else if (const auto direct = Direct()) ip = direct->local;
  else ip = AvailableIPv4();
  if (!ip) return;
  const auto address = MakeAddress(ip);
  auto* peer = base + local_peer_address;
  if (std::memcmp(peer, cached_title_address.data(), cached_title_address.size()) == 0)
    std::memcpy(peer, address.data(), address.size());
  std::memcpy(base + kCachedTitleAddress, address.data(), address.size());
  cached_title_address = address;
}

REX_FUNC(TitleAddress) {
  uint32_t ip = 0;
  if (const auto endpoint = Room::Active()) ip = Room::kVirtualNetwork | endpoint->slot;
  else if (const auto direct = Direct()) ip = direct->local;
  else if (LoopbackTest()) ip = TestAddress(TestNode());
  else ip = AvailableIPv4();
  if (!ctx.r4.u32 || !ip) {
    ctx.r3.u64 = 1;
    return;
  }
  const auto address = MakeAddress(ip);
  std::memcpy(base + ctx.r4.u32, address.data(), address.size());
  if (ctx.lr == kTitleAddressCaller) {
    std::lock_guard lock(title_address_mutex);
    local_peer_address = ctx.r30.u32 + kLocalPeerAddressOffset;
    cached_title_address = address;
  }
  ctx.r3.u64 = 4; // XNET_GET_XNADDR_STATIC
}

REX_FUNC(LocalLink) { ctx.r3.u64 = Room::Active() || Direct() || LoopbackTest() || AvailableIPv4() ? 1 : 0; }

REX_FUNC(CreateKey) {
  RefreshTitleAddress(base);
  if (!ctx.r4.u32 || !ctx.r5.u32) {
    ctx.r3.u64 = 10014; // WSAEFAULT
    return;
  }
  KeyId id;
  Key key;
  arc4random_buf(id.data(), id.size());
  arc4random_buf(key.data(), key.size());
  id[0] &= 0x1f; // Xbox-to-Xbox System Link
  std::memcpy(base + ctx.r4.u32, id.data(), id.size());
  std::memcpy(base + ctx.r5.u32, key.data(), key.size());
  ctx.r3.u64 = 0;
  std::fprintf(stderr, "[GRFS PvP] Created local session key\n");
}

REX_FUNC(RegisterKey) {
  if (!ctx.r4.u32 || !ctx.r5.u32) {
    ctx.r3.u64 = 10014;
    return;
  }
  KeyId id;
  Key key;
  std::memcpy(id.data(), base + ctx.r4.u32, id.size());
  std::memcpy(key.data(), base + ctx.r5.u32, key.size());
  std::lock_guard lock(registry_mutex);
  const auto existing = keys.find(id);
  if (existing != keys.end()) {
    ctx.r3.u64 = existing->second == key ? 0 : 10022; // WSAEINVAL
  } else if (keys.size() < 32) {
    keys.emplace(id, key);
    ctx.r3.u64 = 0;
  } else {
    ctx.r3.u64 = 10055; // WSAENOBUFS
  }
  std::fprintf(stderr, "[GRFS PvP] Register local session key -> %u\n", ctx.r3.u32);
}

REX_FUNC(UnregisterKey) {
  if (!ctx.r4.u32) {
    ctx.r3.u64 = 10014;
    return;
  }
  KeyId id;
  std::memcpy(id.data(), base + ctx.r4.u32, id.size());
  std::lock_guard lock(registry_mutex);
  ctx.r3.u64 = keys.erase(id) ? 0 : 10022;
  std::erase_if(addresses, [&id](const auto& entry) { return entry.second.second == id; });
}

template<int Offset>
void Forward(PPCContext& ctx, uint8_t* base) {
  const auto anchor = reinterpret_cast<std::uintptr_t>(&__imp__NetDll_WSAStartup);
  reinterpret_cast<PPCFunc*>(anchor + Offset)(ctx, base);
}

uint16_t Port(const uint8_t* base, uint32_t guest) {
  return guest ? (static_cast<uint16_t>(base[guest + 2]) << 8) | base[guest + 3] : 0;
}

REX_FUNC(TraceBind) {
  const auto handle = ctx.r4.u32;
  const auto requested = Port(base, ctx.r5.u32);
  auto socket = REX_KERNEL_OBJECTS()->LookupObject<rex::system::XSocket>(handle);
  int bind_error = 0;
  const auto direct = Direct();
  if (socket && !direct && !LoopbackTest() && (requested == 1000 || requested == 1001)) {
    const int result = Room::Bind(static_cast<int>(socket->native_handle()), requested);
    const int error = result < 0 ? errno : 0;
    if (result < 0) rex::system::XThread::SetLastError(10022);
    ctx.r3.s64 = result;
    std::fprintf(stderr, "[GRFS PvP] multiplayer bind guest port %u -> %d errno=%d\n",
                 requested, result, error);
    return;
  }
  if (socket && (requested == 1000 || requested == 1001) && (direct || LoopbackTest())) {
    sockaddr_in local{};
    local.sin_len = sizeof(local);
    local.sin_family = AF_INET;
    local.sin_port = htons(direct ? DirectPort(requested) : TestPort(TestNode(), requested));
    local.sin_addr.s_addr = htonl(direct ? direct->local : INADDR_LOOPBACK);
    const int result = bind(static_cast<int>(socket->native_handle()),
                            reinterpret_cast<sockaddr*>(&local), sizeof(local));
    ctx.r3.s64 = result;
    if (result < 0) {
      bind_error = errno;
      int error = 10022; // WSAEINVAL
      if (bind_error == EACCES || bind_error == EPERM) error = 10013;
      if (bind_error == EADDRINUSE) error = 10048;
      if (bind_error == EADDRNOTAVAIL) error = 10049;
      rex::system::XThread::SetLastError(error);
    }
  } else {
    Forward<kNetDll_bind>(ctx, base);
  }
  sockaddr_in native{};
  socklen_t length = sizeof(native);
  const bool bound = socket && getsockname(static_cast<int>(socket->native_handle()),
                                         reinterpret_cast<sockaddr*>(&native), &length) == 0;
  std::fprintf(stderr, "[GRFS PvP] bind guest port %u -> %08x; host port %u errno=%d\n",
               requested, ctx.r3.u32, bound ? ntohs(native.sin_port) : 0, bind_error);
}

REX_FUNC(TraceSendTo) {
  RefreshTitleAddress(base);
  static unsigned calls = 0;
  const auto destination = ctx.r8.u32;
  const auto port = Port(base, destination);
  if (!destination || (port != 1000 && port != 1001)) {
    Forward<kNetDll_sendto>(ctx, base);
    return;
  }
  const auto handle = ctx.r4.u32;
  const auto buffer = ctx.r5.u32;
  const auto size = ctx.r6.u32;
  const auto flags = ctx.r7.u32;
  auto socket = REX_KERNEL_OBJECTS()->LookupObject<rex::system::XSocket>(handle);
  if (!socket) {
    rex::system::XThread::SetLastError(10038);
    ctx.r3.s64 = -1;
    return;
  }
  if (const auto room = Room::Active()) {
    const auto fd = static_cast<int>(socket->native_handle());
    const auto source_port = Room::GamePort(fd);
    if (!source_port) {
      Forward<kNetDll_sendto>(ctx, base);
      return;
    }
    uint32_t network_ip;
    std::memcpy(&network_ip, base + destination + 4, sizeof(network_ip));
    const auto ip = ntohl(network_ip);
    int remote_slot = -1;
    if (Room::IsVirtualAddress(ip)) remote_slot = ip & 0xff;
    else if (ip == 0xffffffff || ip == (Room::kVirtualNetwork | 255)) remote_slot = 0;
    else if ((ip >> 24) == 127) remote_slot = room->slot;
    if (remote_slot < 0 || (!remote_slot && port != 1001) || size > Room::kMaxPayload) {
      rex::system::XThread::SetLastError(size > Room::kMaxPayload ? 10040 : 10065);
      ctx.r3.s64 = -1;
      return;
    }
    const auto result = Room::Send(fd, Room::kSend, uint8_t(remote_slot), source_port, port,
                                   base + buffer, size, flags);
    if (result < 0) rex::system::XThread::SetLastError(errno == EWOULDBLOCK ? 10035 : 10022);
    ctx.r3.s64 = result;
    if (__atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 50)
      std::fprintf(stderr, "[GRFS PvP] relay send slot %d port %u bytes=%u -> %zd\n",
                   remote_slot, port, size, result);
    return;
  }
  if (!Direct() && !LoopbackTest()) {
    if (const auto local_port = Room::GamePort(static_cast<int>(socket->native_handle()))) {
      uint32_t destination_ip = 0;
      std::memcpy(&destination_ip, base + destination + 4, sizeof(destination_ip));
      if (local_port == 1001 && port == 1001 && destination_ip == UINT32_MAX)
        Room::SaveDiscovery(base + buffer, size);
      ctx.r3.u64 = size;
    } else {
      Forward<kNetDll_sendto>(ctx, base);
    }
    return;
  }
  sockaddr_in native{};
  native.sin_len = sizeof(native);
  native.sin_family = AF_INET;
  // Both guest fields are already stored in network byte order.
  std::memcpy(&native.sin_port, base + destination + 2, sizeof(native.sin_port));
  std::memcpy(&native.sin_addr, base + destination + 4, sizeof(native.sin_addr));
  if (const auto& link = Direct()) {
    native.sin_port = htons(DirectPort(port));
    const auto ip = ntohl(native.sin_addr.s_addr);
    if ((ip >> 24) == 127 || ip == link->local) {
      native.sin_addr.s_addr = htonl(link->local);
    } else {
      native.sin_addr.s_addr = htonl(link->peer);
    }
  } else if (LoopbackTest()) {
    native.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    native.sin_port = htons(TestPort(3 - TestNode(), port));
  }
  const auto result = sendto(static_cast<int>(socket->native_handle()), base + buffer, size, flags,
                             reinterpret_cast<sockaddr*>(&native), sizeof(native));
  const auto error = result < 0 ? errno : 0;
  if (result < 0) {
    const auto code = (error == EAGAIN || error == EWOULDBLOCK) ? 10035 : 10022;
    rex::system::XThread::SetLastError(code);
  }
  ctx.r3.s64 = result;
  if (__atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 50)
    std::fprintf(stderr, "[GRFS PvP] native sendto port %u bytes=%u -> %zd errno=%d\n",
                 ntohs(native.sin_port), size, result, error);
}

REX_FUNC(TraceRecvFrom) {
  RefreshTitleAddress(base);
  static unsigned calls = 0;
  const auto handle = ctx.r4.u32;
  const auto address = ctx.r8.u32;
  auto socket = REX_KERNEL_OBJECTS()->LookupObject<rex::system::XSocket>(handle);
  sockaddr_in local{};
  socklen_t length = sizeof(local);
  const auto fd = socket ? static_cast<int>(socket->native_handle()) : -1;
  const auto registered_port = Room::GamePort(fd);
  if (const auto room_port = registered_port; room_port && Room::Active()) {
    uint32_t source_ip = 0;
    uint16_t source_port = 0;
    const auto received = Room::Receive(fd, room_port, base + ctx.r5.u32, ctx.r6.u32, ctx.r7.u32,
                                        source_ip, source_port);
    if (received < 0) {
      auto error = errno == EMSGSIZE ? 10040 : 10035;
      rex::system::XThread::SetLastError(error);
      ctx.r3.s64 = -1;
      return;
    }
    if (address) {
      auto* guest = base + address;
      std::memset(guest, 0, 16);
      guest[1] = AF_INET;
      std::memcpy(guest + 2, &source_port, sizeof(source_port));
      std::memcpy(guest + 4, &source_ip, sizeof(source_ip));
    }
    if (ctx.r9.u32) {
      const uint32_t size = htonl(16);
      std::memcpy(base + ctx.r9.u32, &size, sizeof(size));
    }
    ctx.r3.s64 = received;
    if (received > 0 && __atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 50)
      std::fprintf(stderr, "[GRFS PvP] recvfrom port %u bytes=%zd via room relay\n",
                   ntohs(source_port), received);
    return;
  }
  if (registered_port && !Direct()) {
    rex::system::XThread::SetLastError(10035);
    ctx.r3.s64 = -1;
    return;
  }
  const auto native_port = getsockname(fd, reinterpret_cast<sockaddr*>(&local), &length) == 0 ?
      ntohs(local.sin_port) : 0;
  const auto port = registered_port ? registered_port :
      (Direct() ? DirectGamePort(native_port) : GamePort(native_port));
  if (const auto& link = Direct(); link && (port == 1000 || port == 1001)) {
    sockaddr_in source{};
    socklen_t source_length = sizeof(source);
    const auto received = recvfrom(fd, base + ctx.r5.u32, ctx.r6.u32, ctx.r7.u32,
                                   reinterpret_cast<sockaddr*>(&source), &source_length);
    const auto ip = ntohl(source.sin_addr.s_addr);
    const auto source_port = DirectGamePort(ntohs(source.sin_port));
    if (received < 0 || (ip != link->peer && ip != link->local) ||
        (source_port != 1000 && source_port != 1001)) {
      rex::system::XThread::SetLastError(10035); // WSAEWOULDBLOCK
      ctx.r3.s64 = -1;
      return;
    }
    if (address) {
      auto* guest = base + address;
      std::memset(guest, 0, 16);
      guest[1] = AF_INET;
      const uint16_t guest_port = htons(source_port);
      std::memcpy(guest + 2, &guest_port, sizeof(guest_port));
      std::memcpy(guest + 4, &source.sin_addr, sizeof(source.sin_addr));
    }
    if (ctx.r9.u32) {
      const uint32_t size = htonl(16);
      std::memcpy(base + ctx.r9.u32, &size, sizeof(size));
    }
    ctx.r3.s64 = received;
    if (received > 0 && __atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 50)
      std::fprintf(stderr, "[GRFS PvP] LAN recvfrom port %u bytes=%zd\n", source_port, received);
    return;
  }
  Forward<kNetDll_recvfrom>(ctx, base);
  if (ctx.r3.s32 >= 0 && address && (port == 1000 || port == 1001)) {
    std::swap(base[address + 2], base[address + 3]);
    const uint16_t guest_port = GamePort(Port(base, address));
    base[address + 2] = guest_port >> 8;
    base[address + 3] = guest_port & 0xff;
    if (LoopbackTest()) {
      const uint32_t peer = htonl(TestAddress(3 - TestNode()));
      std::memcpy(base + address + 4, &peer, sizeof(peer));
    }
  }
  if (ctx.r3.s32 > 0 && __atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 50)
    std::fprintf(stderr, "[GRFS PvP] recvfrom port %u bytes=%d\n", Port(base, address), ctx.r3.s32);
}

template<int Offset, const char* Name>
REX_FUNC(Trace) {
  static unsigned calls = 0;
  const auto arg = ctx.r4.u32;
  const auto caller = ctx.lr;
  Forward<Offset>(ctx, base);
  if (__atomic_fetch_add(&calls, 1, __ATOMIC_RELAXED) < 16)
    std::fprintf(stderr, "[GRFS PvP] %s arg=%x caller=%llx -> %08x\n",
                 Name, arg, static_cast<unsigned long long>(caller), ctx.r3.u32);
}

REX_FUNC(TranslateLocalAddress) {
  RefreshTitleAddress(base);
  const auto address = ctx.r4.u32;
  const auto key_id = ctx.r5.u32;
  const auto output = ctx.r6.u32;
  if ((!Room::Active() && !Direct() && !LoopbackTest()) || !address || !key_id || !output) {
    Forward<kNetDll_XNetXnAddrToInAddr>(ctx, base);
    return;
  }
  KeyId id;
  std::memcpy(id.data(), base + key_id, id.size());
  std::lock_guard lock(registry_mutex);
  if (!keys.contains(id)) {
    ctx.r3.u64 = 10022;
    std::fprintf(stderr, "[GRFS PvP] XNADDR local lookup: key is not registered\n");
    return;
  }
  uint32_t network_ip;
  std::memcpy(&network_ip, base + address, sizeof(network_ip));
  const auto ip = ntohl(network_ip);
  if (!IsSessionAddress(ip)) {
    ctx.r3.u64 = 10022;
    return;
  }
  auto& [cached_address, cached_id] = addresses[ip];
  std::memcpy(cached_address.data(), base + address, cached_address.size());
  cached_id = id;
  std::memcpy(base + output, &network_ip, sizeof(network_ip));
  ctx.r3.u64 = 0;
  std::fprintf(stderr, "[GRFS PvP] XNADDR local lookup: resolved\n");
}

REX_FUNC(TranslateGuestAddress) {
  const uint32_t ip = ctx.r4.u32;
  const uint32_t output = ctx.r5.u32;
  const uint32_t key_output = ctx.r6.u32;
  if (!output || !IsSessionAddress(ip)) {
    Forward<kNetDll_XNetInAddrToXnAddr>(ctx, base);
    return;
  }

  std::lock_guard lock(registry_mutex);
  const auto existing = addresses.find(ip);
  if (existing == addresses.end() && keys.size() != 1) {
    ctx.r3.u64 = 10022;
    return;
  }

  const auto fallback = MakeAddress(ip);

  const auto& [address, id] = existing != addresses.end() ?
      existing->second : std::pair{fallback, keys.begin()->first};
  std::memcpy(base + output, address.data(), address.size());
  if (key_output) std::memcpy(base + key_output, id.data(), id.size());
  ctx.r3.u64 = 0;
  static unsigned calls = 0;
  if (++calls <= 12) std::fprintf(stderr, "[GRFS PvP] IPv4 local lookup: resolved\n");
}

struct Interpose { PPCFunc* replacement; PPCFunc* original; };
__attribute__((used, section("__DATA,__interpose")))
const Interpose kProbe[] = {
  {TranslateLocalAddress, __imp__NetDll_XNetXnAddrToInAddr},
  {TranslateGuestAddress, __imp__NetDll_XNetInAddrToXnAddr},
  {Trace<kNetDll_XNetConnect, nNetDll_XNetConnect>, __imp__NetDll_XNetConnect},
  {Trace<kNetDll_XNetGetConnectStatus, nNetDll_XNetGetConnectStatus>, __imp__NetDll_XNetGetConnectStatus},
  {Trace<kXamUserGetXUID, nXamUserGetXUID>, __imp__XamUserGetXUID},
  {Trace<kXamUserGetSigninInfo, nXamUserGetSigninInfo>, __imp__XamUserGetSigninInfo},
  {Trace<kXMsgInProcessCall, nXMsgInProcessCall>, __imp__XMsgInProcessCall},
  {LocalLink, __imp__NetDll_XNetGetEthernetLinkStatus},
  {TitleAddress, __imp__NetDll_XNetGetTitleXnAddr},
  {CreateKey, __imp__NetDll_XNetCreateKey},
  {RegisterKey, __imp__NetDll_XNetRegisterKey},
  {UnregisterKey, __imp__NetDll_XNetUnregisterKey},
  {TraceBind, __imp__NetDll_bind},
  {TraceSendTo, __imp__NetDll_sendto},
  {TraceRecvFrom, __imp__NetDll_recvfrom},
  {Trace<kNetDll_setsockopt, nNetDll_setsockopt>, __imp__NetDll_setsockopt},
  {Trace<kNetDll_WSARecvFrom, nNetDll_WSARecvFrom>, __imp__NetDll_WSARecvFrom},
  {Trace<kNetDll_WSASendTo, nNetDll_WSASendTo>, __imp__NetDll_WSASendTo},
  {Trace<kXMsgStartIORequest, nXMsgStartIORequest>, __imp__XMsgStartIORequest},
};
}  // namespace

extern "C" __attribute__((visibility("default"))) int GRFSConfigureRoom(
    unsigned slot, unsigned port, const char* cookie) {
  const auto endpoint = Room::Parse(slot, port, cookie);
  if (!endpoint) return 0;
  const auto previous = Room::Active();
  Room::SetEndpoint(endpoint);
  if (!Room::RegisterBoundSockets()) {
    Room::SetEndpoint(previous);
    return 0;
  }
  {
    std::lock_guard lock(direct_mutex);
    direct_link.reset();
  }
  {
    std::lock_guard lock(registry_mutex);
    addresses.clear();
  }
  refresh_title_address.store(true, std::memory_order_release);
  return 1;
}

extern "C" __attribute__((visibility("default"))) int GRFSConfigureLAN(const char* ip) {
  auto link = FindDirectLink(ip);
  if (!link) return 0;
  Room::SetEndpoint({});
  {
    std::lock_guard lock(direct_mutex);
    direct_link = link;
  }
  {
    std::lock_guard lock(registry_mutex);
    addresses.clear();
  }
  refresh_title_address.store(true, std::memory_order_release);
  return 1;
}

extern "C" __attribute__((visibility("default"))) void GRFSClearMultiplayer() {
  Room::SetEndpoint({});
  {
    std::lock_guard lock(direct_mutex);
    direct_link.reset();
  }
  {
    std::lock_guard lock(registry_mutex);
    addresses.clear();
  }
  refresh_title_address.store(true, std::memory_order_release);
}
