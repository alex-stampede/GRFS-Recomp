// grfs - ReXGlue Recompiled Project
//
// Customize your app by overriding virtual hooks from rex::ReXApp.

#pragma once

#include <rex/rex_app.h>
#include <rex/runtime.h>
#include <cstdio>
#include <cstdlib>
#include <rex/cvar.h>
#include <rex/input/input_system.h>
#include "grfs_pc_options.h"
#include "grfs_online_menu.h"
#include <rex/ui/keybinds.h>
#include <rex/input/mnk/mnk_input_driver.h>
#include "grfs_frame_counter.h"

class GrfsApp : public rex::ReXApp {
 public:
  using rex::ReXApp::ReXApp;

  static std::unique_ptr<rex::ui::WindowedApp> Create(
      rex::ui::WindowedAppContext& ctx) {
    return std::unique_ptr<GrfsApp>(new GrfsApp(ctx, "grfs",
        PPCImageConfig));
  }

  // Store editable PC preferences with user data, outside the signed app.
  void OnConfigurePaths(rex::PathConfig& paths) override {
    std::filesystem::create_directories(paths.user_data_root);
    paths.config_path = paths.user_data_root / "grfs.toml";
    pc_config_ = paths.config_path;
  }

  void OnConfigureFonts(ImFontAtlas* atlas) override {
#if REX_PLATFORM_MAC
    // Read the system font on this Mac; no third-party font is redistributed.
    const auto path = "/System/Library/Fonts/Supplemental/Arial.ttf";
    if (std::filesystem::exists(path))
      pc_font_ = atlas->AddFontFromFileTTF(path, 16.0f);
#endif
  }

  void OnCreateDialogs(rex::ui::ImGuiDrawer* drawer) override {
    grfs::options::restart_game = [this] {
      const char* path = std::getenv("GRFS_RESTART_REQUEST");
      const char* token = std::getenv("GRFS_RESTART_TOKEN");
      if (!path || !*path || !token || !*token) return false;
      try {
        const std::filesystem::path request(path);
        auto temporary = request; temporary += ".tmp";
        std::ofstream file;
        file.exceptions(std::ios::badbit | std::ios::failbit);
        file.open(temporary); file << token; file.close();
        std::filesystem::rename(temporary, request);
      } catch (const std::exception&) { return false; }
      REXLOG_INFO("[GRFS RESTART] preferences saved; requesting window close");
      // Use the window close path; quitting the UI loop directly skips
      // title termination and can deadlock while joining guest threads.
      app_context().CallInUIThreadDeferred([this] { if (window()) window()->RequestClose(); });
      return true;
    };
    pc_drawer_ = drawer;
    pc_options_ = std::make_unique<grfs::options::Dialog>(drawer, pc_config_, pc_font_);
    // A registered empty ImGui dialog still forces continuous host repaints.
    // Keep the object alive, but attach it only while native Options is open.
    drawer->RemoveDialog(pc_options_.get());
    online_menu_ = std::make_unique<grfs::online::Menu>(drawer, pc_font_);
    drawer->RemoveDialog(online_menu_.get());
    grfs::options::visibility_changed = [this, alive = pc_alive_] {
      app_context().CallInUIThreadDeferred([this, alive] {
        if (!alive->load()) return;
        const bool options_visible = grfs::options::native_open.load();
        const bool online_visible = grfs::online::current_mode.load() != grfs::online::Mode::None;
        if (options_visible != pc_options_attached_) {
          if (options_visible) pc_drawer_->AddDialog(pc_options_.get());
          else pc_drawer_->RemoveDialog(pc_options_.get());
          pc_options_attached_ = options_visible;
        }
        if (online_visible != online_menu_attached_) {
          if (online_visible) pc_drawer_->AddDialog(online_menu_.get());
          else pc_drawer_->RemoveDialog(online_menu_.get());
          online_menu_attached_ = online_visible;
        }
      });
    };
    grfs::options::ApplyPerformanceHUD(rex::cvar::GetFlagByName("grfs_performance_hud") == "true");
    rex::ui::RegisterBind("bind_grfs_pc_options", "F5", "PC settings inside game Options", [] {
      if (grfs::options::native_open.load())
        grfs::options::panel_open = !grfs::options::panel_open.load();
    });
    rex::ui::RegisterBind("bind_grfs_coop_controls", "F8", "Show or hide co-op room controls", [] {
      const auto mode = grfs::online::current_mode.load();
      if (mode == grfs::online::Mode::Campaign || mode == grfs::online::Mode::Guerrilla)
        grfs::online::toggle_controls.store(true);
    });
    rex::ui::RegisterBind("bind_grfs_mouse_capture", "F6",
        "Capture / release mouse camera (F6)", [] {
      if (!grfs::options::native_open.load())
        rex::input::mnk::SetMouseLookActive(!rex::input::mnk::IsMouseLookActive());
    });
  }

  void OnPostSetup() override {
    // Existing configurations may still contain the old default.
    if (rex::cvar::GetFlagByName("bind_grfs_coop_controls") == "F7")
      rex::cvar::ResetToDefault("bind_grfs_coop_controls");
    if (auto* input = static_cast<rex::input::InputSystem*>(runtime()->input_system())) {
      input->SetActiveCallback([this] {
        const auto& io = pc_drawer_->GetIO();
        return !grfs::options::panel_open.load() && !io.WantCaptureMouse && !io.WantCaptureKeyboard;
      });
    }
  }

  void OnShutdown() override {
    {
      std::lock_guard<std::mutex> lock(grfs::options::visibility_mutex);
      pc_alive_->store(false);
      grfs::options::visibility_changed = {};
    }
    grfs::options::restart_game = {};
    grfs::options::ApplyPerformanceHUD(false);
    online_menu_.reset();
    pc_options_.reset();
  }

  // Optional read-only snapshot for callback-table analysis. Disabled normally.
  void OnPostLoadXexImage() override {
    const char* output = std::getenv("REX_GRFS_IMAGE_DUMP");
    if (!output || !*output) return;
    if (auto* file = std::fopen(output, "wb")) {
      const auto& image = PPCImageConfig;
      const auto count = std::fwrite(runtime()->memory()->virtual_membase() +
          image.image_base, 1, image.image_size, file);
      std::fclose(file);
      std::fprintf(stderr, "[GRFS IMAGE DUMP] base=0x%08X bytes=%zu expected=%u\n",
          image.image_base, count, image.image_size);
    } else {
      std::perror("GRFS image dump");
    }
  }

 private:
  std::filesystem::path pc_config_;
  rex::ui::ImGuiDrawer* pc_drawer_ = nullptr;
  ImFont* pc_font_ = nullptr;
  std::unique_ptr<grfs::options::Dialog> pc_options_;
  std::unique_ptr<grfs::online::Menu> online_menu_;
  bool pc_options_attached_ = false;
  bool online_menu_attached_ = false;
  std::shared_ptr<std::atomic<bool>> pc_alive_ = std::make_shared<std::atomic<bool>>(true);

  // Override virtual hooks for customization:
  // void OnPostInitLogging() override {}
  // void OnPreSetup(rex::RuntimeConfig& config) override {}
  // void OnLoadXexImage(std::string& xex_image) override {}
  // void OnPostLoadXexImage() override {}
  // void OnPostSetup() override {}
  // void OnCreateDialogs(rex::ui::ImGuiDrawer* drawer) override {}
  // std::unique_ptr<rex::ui::ImGuiDialog> CreateAchievementsOverlay() override;
  // std::unique_ptr<rex::ui::AchievementNotificationDialog>
  // CreateAchievementNotificationDialog() override;
  // void OnShutdown() override {}
  // void OnConfigurePaths(rex::PathConfig& paths) override {}
};


// Opt-in presets in F4 > GRFS. Existing controller settings stay unchanged
// until a preset is explicitly selected; Save to config persists the choice.
REXCVAR_DEFINE_COMMAND(grfs_pc_controls, ([] {
  const std::pair<const char*, const char*> values[] = {
    {"mnk_mode", "true"}, {"mnk_mouse", "true"},
    {"keybind_a", "Space,Semicolon"}, {"keybind_b", "C,Backspace"},
    {"keybind_x", "R"}, {"keybind_y", "Q"},
    {"keybind_left_trigger", "RMB"}, {"keybind_right_trigger", "LMB"},
    {"keybind_left_shoulder", "G"}, {"keybind_right_shoulder", "E"},
    {"keybind_lstick_press", "F"}, {"keybind_rstick_press", "MMB"},
    {"keybind_start", "Escape,Return"}, {"keybind_back", "Tab"}
  };
  for (const auto& [name, value] : values) rex::cvar::SetFlagByName(name, value);
  rex::input::mnk::SetMouseLookActive(true);
}), "GRFS/Controls", "Apply PC preset: WASD, mouse aim/fire, R reload; F6 releases mouse");

REXCVAR_DEFINE_COMMAND(grfs_language_english, [] {
  rex::cvar::SetFlagByName("user_language", "1");
}, "GRFS/Language", "English menus: save config and restart the game");
REXCVAR_DEFINE_COMMAND(grfs_language_spanish, [] {
  rex::cvar::SetFlagByName("user_language", "5");
}, "GRFS/Language", "Spanish menus: save config and restart the game");
REXCVAR_DEFINE_COMMAND(grfs_language_french, [] {
  rex::cvar::SetFlagByName("user_language", "4");
}, "GRFS/Language", "French menus: save config and restart the game");
