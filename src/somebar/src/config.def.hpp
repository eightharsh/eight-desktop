// somebar - dwl bar
// See LICENSE file for copyright and license details.

#pragma once
#include "common.hpp"

constexpr bool topbar = true;

// The values are in eight-theme.hpp, generated from theme/theme.toml:
// change them there and run tools/patches theme.
#include <array>
#include "eight-theme.hpp"

constexpr int paddingX = EIGHT_PADDING_X;
constexpr int paddingY = EIGHT_PADDING_Y;

// See https://docs.gtk.org/Pango/type_func.FontDescription.from_string.html
constexpr const char* font = EIGHT_FONT;

constexpr ColorScheme colorInactive = {Color(EIGHT_TEXT), Color(EIGHT_BACKGROUND)};
constexpr ColorScheme colorEmpty = {Color(EIGHT_EMPTY), Color(EIGHT_BACKGROUND)};
constexpr ColorScheme colorActive = {Color(EIGHT_SELECTION_TEXT), Color(EIGHT_SELECTION)};
constexpr const char* termcmd[] = {"foot", nullptr};

static std::vector<std::string> tagNames = {
	"1", "2", "3", "4", "5",
};

// No clicks on the bar run anything: upstream's right click on the status
// text opened a terminal. (Clicks on the tags are handled in bar.cpp.)
constexpr std::array<Button, 0> buttons{};
