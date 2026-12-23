#include <ghostty/vt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
/* What libghostty-vt shows for the inputs of scripts/vt/compare-printing.py: records of rows, columns, length (32 bits
   each) and bytes on stdin, a line for each on stdout. A line has every cell of the screen (W: two columns, t: the
   second of them, then its scalars in hex), rows ended by a slash, and the cursor's row, column and pending wrap. */
int main(void) {
  uint32_t head[3];
  while (fread(head, 4, 3, stdin) == 3) {
    uint8_t *bytes = malloc(head[2] + 1);
    if (fread(bytes, 1, head[2], stdin) != head[2]) return 1;
    GhosttyTerminal t = NULL;
    if (ghostty_terminal_new(NULL, &t, head[1], head[0]) != GHOSTTY_SUCCESS) return 2;
    ghostty_terminal_vt_write(t, (const uint8_t *)"\033[?2027h", 8);
    ghostty_terminal_vt_write(t, bytes, head[2]);
    for (uint32_t y = 0; y < head[0]; y++) {
      for (uint32_t x = 0; x < head[1]; x++) {
        GhosttyPoint p = {0};
        p.tag = GHOSTTY_POINT_TAG_ACTIVE; p.value.coordinate.x = x; p.value.coordinate.y = y;
        GhosttyGridRef ref = GHOSTTY_INIT_SIZED(GhosttyGridRef);
        GhosttyCell c; GhosttyCellWide w; uint32_t buf[128]; size_t n = 0;
        if (ghostty_terminal_grid_ref(t, p, &ref) != GHOSTTY_SUCCESS) return 3;
        ghostty_grid_ref_cell(&ref, &c);
        ghostty_cell_get(c, GHOSTTY_CELL_DATA_WIDE, &w);
        ghostty_grid_ref_graphemes(&ref, buf, 128, &n);
        printf("%s", w == GHOSTTY_CELL_WIDE_WIDE ? "W" : w == GHOSTTY_CELL_WIDE_SPACER_TAIL ? "t" : "");
        for (size_t i = 0; i < n; i++) if (buf[i]) printf("%s%x", i ? "+" : "", buf[i]);
        printf(",");
      }
      printf("/");
    }
    uint16_t cx, cy; bool wrap;
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_X, &cx);
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &cy);
    ghostty_terminal_get(t, GHOSTTY_TERMINAL_DATA_CURSOR_PENDING_WRAP, &wrap);
    printf(" %u,%u,%d\n", cy, cx, wrap);
    ghostty_terminal_free(t);
    free(bytes);
  }
  return 0;
}
