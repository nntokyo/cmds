#include <ghostty/vt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* What libghostty-vt shows for the inputs of scripts/vt/compare-printing.py, a line for each on stdout. An input on stdin
   is, in 32-bit numbers, the rows, the columns and the number of parts; then for each part its length, its bytes, and the
   rows and columns the terminal is resized to after it (0: not).

   A line has the rows of the history and of the screen. A cell is W (two columns), t (the second of them) or nothing, then
   its scalars in hex, then ~ and its style, link (L) and protection (P) when it has any; cells end with a comma, rows with their marks (w: goes
   on in the next, p: prompt, c: its continuation) and a slash, the history with a bar. Last the cursor's row, column and
   pending wrap. */

static void color(char name, GhosttyStyleColor c) {
  if (c.tag == GHOSTTY_STYLE_COLOR_PALETTE) printf("%c%u", name, c.value.palette);
  if (c.tag == GHOSTTY_STYLE_COLOR_RGB) printf("%c%02x%02x%02x", name, c.value.rgb.r, c.value.rgb.g, c.value.rgb.b);
}

static int row(GhosttyTerminal t, GhosttyPointTag tag, uint32_t y, uint16_t cols) {
  for (uint32_t x = 0; x < cols; x++) {
    GhosttyPoint p = {0};
    p.tag = tag; p.value.coordinate.x = x; p.value.coordinate.y = y;
    GhosttyGridRef ref = GHOSTTY_INIT_SIZED(GhosttyGridRef);
    GhosttyStyle s = GHOSTTY_INIT_SIZED(GhosttyStyle);
    GhosttyCell c; GhosttyCellWide w; GhosttyRow r; uint32_t buf[128]; size_t n = 0; bool link = false, guarded = false;
    if (ghostty_terminal_grid_ref(t, p, &ref) != GHOSTTY_SUCCESS) return 1;
    ghostty_grid_ref_cell(&ref, &c);
    ghostty_cell_get(c, GHOSTTY_CELL_DATA_WIDE, &w);
    ghostty_cell_get(c, GHOSTTY_CELL_DATA_HAS_HYPERLINK, &link);
    ghostty_cell_get(c, GHOSTTY_CELL_DATA_PROTECTED, &guarded);
    ghostty_grid_ref_graphemes(&ref, buf, 128, &n);
    ghostty_grid_ref_style(&ref, &s);
    GhosttyCellContentTag content;
    ghostty_cell_get(c, GHOSTTY_CELL_DATA_CONTENT_TAG, &content);
    printf("%s", w == GHOSTTY_CELL_WIDE_WIDE ? "W" : w == GHOSTTY_CELL_WIDE_SPACER_TAIL ? "t" : "");
    for (size_t i = 0; i < n; i++) if (buf[i]) printf("%s%x", i ? "+" : "", buf[i]);
    /* An erased cell keeps its background as its content. */
    if (content == GHOSTTY_CELL_CONTENT_BG_COLOR_PALETTE) {
      s.bg_color.tag = GHOSTTY_STYLE_COLOR_PALETTE;
      ghostty_cell_get(c, GHOSTTY_CELL_DATA_COLOR_PALETTE, &s.bg_color.value.palette);
    } else if (content == GHOSTTY_CELL_CONTENT_BG_COLOR_RGB) {
      s.bg_color.tag = GHOSTTY_STYLE_COLOR_RGB;
      ghostty_cell_get(c, GHOSTTY_CELL_DATA_COLOR_RGB, &s.bg_color.value.rgb);
    }
    if (s.fg_color.tag || s.bg_color.tag || s.underline_color.tag || s.underline || s.bold || s.faint || s.italic || s.blink ||
        s.inverse || s.invisible || s.strikethrough || s.overline || link || guarded) printf("~");
    color('f', s.fg_color); color('b', s.bg_color); color('u', s.underline_color);
    if (s.underline) printf("U%d", (int)s.underline);
    printf("%s%s%s%s%s%s%s%s%s%s,", s.bold ? "B" : "", s.faint ? "F" : "", s.italic ? "I" : "", s.blink ? "K" : "",
           s.inverse ? "V" : "", s.invisible ? "H" : "", s.strikethrough ? "S" : "", s.overline ? "O" : "", link ? "L" : "", guarded ? "P" : "");
    if (x + 1 == cols) {
      bool wrap = false; GhosttyRowSemanticPrompt prompt = 0;
      ghostty_grid_ref_row(&ref, &r);
      ghostty_row_get(r, GHOSTTY_ROW_DATA_WRAP, &wrap);
      ghostty_row_get(r, GHOSTTY_ROW_DATA_SEMANTIC_PROMPT, &prompt);
      printf("%s%s/", wrap ? "w" : "", prompt == GHOSTTY_ROW_SEMANTIC_PROMPT ? "p" : prompt == GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION ? "c" : "");
    }
  }
  return 0;
}

static bool number(uint32_t *n) { return fread(n, 4, 1, stdin) == 1; }

int main(void) {
  uint32_t rows, cols, parts;
  while (number(&rows) && number(&cols) && number(&parts)) {
    GhosttyTerminal t = NULL;
    if (ghostty_terminal_new(NULL, &t, cols, rows) != GHOSTTY_SUCCESS) return 2;
    /* The app's default. */
    ghostty_terminal_vt_write(t, (const uint8_t *)"\033[?2027h", 8);
    for (uint32_t i = 0; i < parts; i++) {
      uint32_t length, new_rows, new_cols;
      if (!number(&length)) return 1;
      uint8_t *bytes = malloc(length + 1);
      if (fread(bytes, 1, length, stdin) != length || !number(&new_rows) || !number(&new_cols)) return 1;
      ghostty_terminal_vt_write(t, bytes, length);
      free(bytes);
      if (new_rows) {
        if (ghostty_terminal_resize(t, new_cols, new_rows, 0, 0) != GHOSTTY_SUCCESS) return 4;
        rows = new_rows; cols = new_cols;
      }
    }
    size_t history = 0;
    GhosttyTerminalScreen screen;
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen);
    /* The alternate screen has none to speak of. */
    if (screen == GHOSTTY_TERMINAL_SCREEN_PRIMARY) ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_SCROLLBACK_ROWS, &history);
    for (uint32_t y = 0; y < history; y++) if (row(t, GHOSTTY_POINT_TAG_HISTORY, y, cols)) return 3;
    printf("|");
    for (uint32_t y = 0; y < rows; y++) if (row(t, GHOSTTY_POINT_TAG_ACTIVE, y, cols)) return 3;
    uint16_t cx, cy; bool wrap;
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_X, &cx);
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &cy);
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &wrap);
    printf(" %u,%u,%d\n", cy, cx, wrap);
    ghostty_terminal_free(t);
  }
  return 0;
}
