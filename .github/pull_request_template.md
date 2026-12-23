## What and why

## Acts on its own?

Timers, retries, reloads, watches, text typed into a pane, layout that changes its own size. "No", or for each one
([Loops, repeats and limits](../docs/internals/architecture.md#loops-repeats-and-limits)):

- **Trigger**: what starts it, and can its own effect start it again?
- **Stop**: what ends it with nobody at the Mac?
- **Re-entrancy**: what happens when the trigger comes while it runs?
- **Limit**: how many times in a row at most, and the test that plays the endless case?

## Checks
