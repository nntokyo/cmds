# Sprite reference images

Copied unchanged from libghostty's `src/font/sprite/testdata` (MIT License, Copyright (c) 2024 Mitchell Hashimoto,
Ghostty contributors), at the commit `vendor/ghostty` pins. Each is a 16 × 16 grid of the cells of U+2500–25FF with a
quarter cell of padding on each side, drawn by `Face.zig`'s `testDrawRanges` for the cell size and line thickness in
its name. `VTSpriteTests` compares the own sprites with them.
