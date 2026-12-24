#pragma once

#include <atomic>
#include <dlfcn.h>
#include <imgui.h>
#include <rex/cvar.h>
#include <rex/ui/imgui_dialog.h>
#include "grfs_menu_style.h"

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
    ImGui::PushStyleColor(ImGuiCol_WindowBg, menu_style::panel_background);
    ImGui::PushStyleColor(ImGuiCol_Border, menu_style::panel_border);
    ImGui::PushStyleColor(ImGuiCol_Separator, menu_style::panel_border);
    ImGui::PushStyleVar(ImGuiStyleVar_WindowPadding, ImVec2(12, 10));
    ImGui::PushStyleVar(ImGuiStyleVar_ItemSpacing, ImVec2(8, 7));
    ImGui::Begin("##grfs_online_rooms", nullptr, ImGuiWindowFlags_AlwaysAutoResize |
        ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoSavedSettings |
        ImGuiWindowFlags_NoFocusOnAppearing);
    ImGui::TextColored(ImVec4(0.66f, 0.9f, 0.94f, 1.0f), "%s",
                       text("// ONLINE ROOMS", "// SALAS EN LÍNEA"));
    ImGui::Separator();
    const ImVec2 room_button_size(182 * scale, 33 * scale);
    if (menu_style::Button(text("Create Private Room", "Crear sala privada"), room_button_size))
      Action(1, game_mode);
    ImGui::SameLine();
    if (menu_style::Button(text("Join with Code", "Unirse con código"), room_button_size))
      Action(2, game_mode);
    if (menu_style::Button(text("Servers", "Servidores"), room_button_size,
                           menu_style::ButtonRole::Primary))
      Action(5, game_mode);
    ImGui::SameLine();
    if (menu_style::Button(text("Create Public Room", "Crear sala pública"), room_button_size))
      Action(6, game_mode);
    if (menu_style::Button(text("LAN settings", "Configurar LAN"), {}, menu_style::ButtonRole::Secondary)) Action(3, game_mode);
    if (mode == 1 || mode == 2 || mode == 4) {
      ImGui::SameLine();
      if (menu_style::Button(text("Disconnect", "Desconectar"), {}, menu_style::ButtonRole::Secondary)) Action(4, game_mode);
      if (mode == 4)
        ImGui::TextUnformatted(text("Connected in another mode.", "Conectado en otro modo."));
      else
        ImGui::TextUnformatted(text("Connected. Open Local Games.",
                                   "Conectado. Abre Partidas locales."));
    } else if (mode == 3) {
      ImGui::SameLine();
      ImGui::TextUnformatted(text("Connecting…", "Conectando…"));
    }
    if (game_mode != Mode::PvP && menu_style::Button(text("Hide (F8)", "Ocultar (F8)"), {},
                                                      menu_style::ButtonRole::Secondary))
      expanded_ = false;
    ImGui::End();
    ImGui::PopStyleVar(2);
    ImGui::PopStyleColor(3);
    ImGui::PopFont();
  }
  ImFont* font_;
  unsigned generation_ = 0;
  int previous_status_ = 0;
  bool expanded_ = true;
};
}  // namespace grfs::online
