#pragma once

#include <atomic>
#include <dlfcn.h>
#include <imgui.h>
#include <rex/cvar.h>
#include <rex/ui/imgui_dialog.h>

namespace grfs::online {

enum class Mode : int { None = -1, PvP = 0, Campaign = 1, Guerrilla = 2 };
inline std::atomic<Mode> current_mode{Mode::None};
inline std::atomic<unsigned> screen_generation{0};
inline std::atomic<bool> toggle_controls{false};

inline void Action(int action, Mode mode) {
  using Callback = void (*)(int, int, int);
  static auto invoke = reinterpret_cast<Callback>(dlsym(RTLD_DEFAULT, "GRFSOnlineMenuModeAction"));
  if (invoke) invoke(action, rex::cvar::GetFlagByName("user_language") == "5", static_cast<int>(mode));
}

class Menu final : public rex::ui::ImGuiDialog {
 public:
  Menu(rex::ui::ImGuiDrawer* drawer, ImFont* font) : ImGuiDialog(drawer), font_(font) {}

 private:
  void OnDraw(ImGuiIO& io) override {
    const bool spanish = rex::cvar::GetFlagByName("user_language") == "5";
    const auto text = [spanish](const char* english, const char* translated) {
      return spanish ? translated : english;
    };
    const auto game_mode = current_mode.load();
    if (game_mode == Mode::None) return;
    using Status = int (*)(int);
    static auto status = reinterpret_cast<Status>(dlsym(RTLD_DEFAULT, "GRFSOnlineMenuModeStatus"));

    const int mode = status ? status(static_cast<int>(game_mode)) : 0;
    if (game_mode != Mode::PvP) {
      const auto generation = screen_generation.load();
      if (generation != generation_) {
        generation_ = generation;
        expanded_ = true;
        previous_status_ = mode;
      }
      if ((mode == 1 || mode == 2) && mode != previous_status_) expanded_ = false;
      previous_status_ = mode;
      if (toggle_controls.exchange(false)) expanded_ = !expanded_;
      if (!expanded_) return;
    }
    const float scale = std::max(1.0f, io.DisplaySize.y / 900.0f);
    ImGui::PushFont(font_);
    ImGui::SetNextWindowPos(ImVec2(io.DisplaySize.x * 0.925f, io.DisplaySize.y * 0.835f),
                            ImGuiCond_Always, ImVec2(1.0f, 1.0f));
    ImGui::SetNextWindowBgAlpha(0.95f);
    ImGui::PushStyleColor(ImGuiCol_WindowBg, ImVec4(0.025f, 0.055f, 0.075f, 0.98f));
    ImGui::PushStyleColor(ImGuiCol_Button, ImVec4(0.09f, 0.25f, 0.33f, 1.0f));
    ImGui::PushStyleColor(ImGuiCol_ButtonHovered, ImVec4(0.13f, 0.38f, 0.49f, 1.0f));
    ImGui::Begin("##grfs_online_rooms", nullptr, ImGuiWindowFlags_AlwaysAutoResize |
        ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoSavedSettings |
        ImGuiWindowFlags_NoFocusOnAppearing);
    ImGui::TextUnformatted(text("ONLINE ROOMS", "SALAS EN LÍNEA"));
    if (ImGui::Button(text("Create Private Room", "Crear sala privada"), ImVec2(142 * scale, 29 * scale)))
      Action(1, game_mode);
    ImGui::SameLine();
    if (ImGui::Button(text("Join with Code", "Unirse con código"), ImVec2(156 * scale, 29 * scale)))
      Action(2, game_mode);
    if (ImGui::Button(text("Servers", "Servidores"), ImVec2(142 * scale, 29 * scale)))
      Action(5, game_mode);
    ImGui::SameLine();
    if (ImGui::Button(text("Create Public Room", "Crear sala pública"), ImVec2(156 * scale, 29 * scale)))
      Action(6, game_mode);
    if (ImGui::Button(text("LAN settings", "Configurar LAN"))) Action(3, game_mode);
    if (mode == 1 || mode == 2 || mode == 4) {
      ImGui::SameLine();
      if (ImGui::Button(text("Disconnect", "Desconectar"))) Action(4, game_mode);
      if (mode == 4)
        ImGui::TextUnformatted(text("Connected in another mode.", "Conectado en otro modo."));
      else
        ImGui::TextUnformatted(text("Connected. Open Local Games.",
                                   "Conectado. Abre Partidas locales."));
    } else if (mode == 3) {
      ImGui::SameLine();
      ImGui::TextUnformatted(text("Connecting…", "Conectando…"));
    }
    if (game_mode != Mode::PvP && ImGui::SmallButton(text("Hide (F7)", "Ocultar (F7)")))
      expanded_ = false;
    ImGui::End();
    ImGui::PopStyleColor(3);
    ImGui::PopFont();
  }
  ImFont* font_;
  unsigned generation_ = 0;
  int previous_status_ = 0;
  bool expanded_ = true;
};
}  // namespace grfs::online
