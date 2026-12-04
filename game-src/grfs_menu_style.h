#pragma once

#include <algorithm>
#include <imgui.h>

namespace grfs::menu_style {

inline constexpr ImVec4 panel_background(0.032f, 0.063f, 0.081f, 0.96f);
inline constexpr ImVec4 panel_border(0.27f, 0.52f, 0.58f, 0.7f);

enum class ButtonRole { Standard, Primary, Secondary };

inline bool Button(const char* label, ImVec2 size = {}, ButtonRole role = ButtonRole::Standard,
                   bool selected = false) {
  const ImGuiStyle& style = ImGui::GetStyle();
  const char* label_end = label;
  while (*label_end && !(label_end[0] == '#' && label_end[1] == '#')) ++label_end;
  const ImVec2 text_size = ImGui::CalcTextSize(label, label_end);
  const float unit = ImGui::GetFontSize() / 16.0f;
  const float inset = 24.0f * unit;
  size.x = std::max(size.x, text_size.x + inset + 12.0f * unit);
  size.y = std::max(size.y, ImGui::GetFrameHeight());

  const ImVec4 transparent(0, 0, 0, 0);
  ImGui::PushStyleColor(ImGuiCol_Button, transparent);
  ImGui::PushStyleColor(ImGuiCol_ButtonHovered, transparent);
  ImGui::PushStyleColor(ImGuiCol_ButtonActive, transparent);
  ImGui::PushStyleColor(ImGuiCol_Text, transparent);
  ImGui::PushStyleVar(ImGuiStyleVar_FrameBorderSize, 0.0f);
  const bool pressed = ImGui::Button(label, size);
  ImGui::PopStyleVar();
  ImGui::PopStyleColor(4);
  if (!ImGui::IsItemVisible()) return pressed;

  const auto lo = ImGui::GetItemRectMin();
  const auto hi = ImGui::GetItemRectMax();
  const float cut = 10.0f * unit;
  const float mid = (lo.y + hi.y) * 0.5f;
  const bool lit = ImGui::IsItemHovered() || ImGui::IsItemFocused() || selected;
  const bool active = ImGui::IsItemActive();
  const bool primary = role == ButtonRole::Primary;
  const bool secondary = role == ButtonRole::Secondary;
  const ImVec4 fill = active ? ImVec4(0.59f, 0.89f, 0.93f, 1.0f)
                    : lit ? ImVec4(0.87f, 0.96f, 0.96f, 1.0f)
                    : primary ? ImVec4(0.10f, 0.27f, 0.31f, 0.98f)
                    : ImVec4(0.04f, 0.11f, 0.15f, secondary ? 0.52f : 0.94f);
  const ImVec4 edge = lit || active ? ImVec4(0.12f, 0.53f, 0.59f, 1.0f)
                    : ImVec4(0.39f, 0.77f, 0.83f, primary ? 0.93f : 0.69f);
  const ImVec4 ink = lit || active ? ImVec4(0.03f, 0.12f, 0.16f, 1.0f)
                                   : ImVec4(0.89f, 0.96f, 0.97f, 1.0f);
  const ImVec2 shape[] = {{lo.x, lo.y}, {hi.x - cut, lo.y}, {hi.x, lo.y + cut},
                          {hi.x, hi.y}, {lo.x + cut, hi.y}, {lo.x, hi.y - cut}};
  const ImVec2 arrow[] = {{lo.x + 8 * unit, mid - 4 * unit}, {lo.x + 12 * unit, mid},
                          {lo.x + 8 * unit, mid + 4 * unit}};
  auto* draw = ImGui::GetWindowDrawList();
  const ImU32 rail = ImGui::GetColorU32(edge);
  draw->AddConvexPolyFilled(shape, 6, ImGui::GetColorU32(fill));
  draw->AddPolyline(shape, 6, rail, ImDrawFlags_Closed, unit);
  draw->AddPolyline(arrow, 3, rail, ImDrawFlags_None, (primary || lit ? 2.0f : 1.2f) * unit);
  if (primary || lit) {
    draw->AddLine(ImVec2(hi.x - 30 * unit, hi.y - 3 * unit),
                  ImVec2(hi.x - 4 * unit, hi.y - 3 * unit), rail, 1.5f * unit);
  }
  draw->AddText(ImVec2(lo.x + inset, mid - text_size.y * 0.5f),
                ImGui::GetColorU32(ink), label, label_end);
  return pressed;
}

}  // namespace grfs::menu_style
