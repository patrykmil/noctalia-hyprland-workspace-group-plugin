# Workspace Groups

Two-dimensional workspaces for Noctalia (Hyprland). Each group owns a buffer of
ten system workspaces: the first group gets 1-10, the second 11-20, and so on.
Groups have no custom name - they are shown as roman numerals by position
(I, II, III, ...). Inside a group you only see local numbers, so group II with
`1, 2, 7` is really system workspaces `11, 12, 17`. A group can hold at most ten
workspaces.

A workspace belongs to its group only while it holds windows: the first window
on a slot adds it, and the last window leaving drops it again from the bar, the
picker and `focus-next`. The empty workspace you are on stays on the bar until
you leave it, and an empty group starts at workspace 1.

The bar widget replaces the built-in `workspaces` widget in `noctalia.toml` and
keeps its look (it reads the `[widget.workspace-groups]` settings):

```toml
[widget.workspace-groups]
type = "patrykmil/groups:workspace-groups"
```

The first button shows the active group's numeral and opens a picker panel: one
row per group with its numeral and icons of the programs open in it (one icon
per window, sorted by workspace and then on-screen position; click one to focus
that window). Icons stay left-aligned, workspace segments are separated by
boundary lines, and the row is split into one drop zone per workspace - used
ones, empty slots before or between them, and one free slot after the last - so
drag an icon onto a slot to move that window there silently (the zone widens
while a window is dragged over it); empty groups offer workspace 1. Inside a
used workspace the nearest gap between its icons lights up and expands while a
window is dragged over it - drop there to insert the window at exactly that
position (a window from another workspace is moved over first). Hovering a
numeral turns it into the delete button for that group. The pills after the
group button show the active group's workspaces and click through to the mapped
system workspace.

State lives in `~/.config/workgroups.json` and is shared with the `workgroups`
CLI, so keybinds use local numbers:

```sh
workgroups list            # show groups, their buffer and local -> system mapping
workgroups current         # current group and local workspace, e.g. "II 2"
workgroups focus 2         # focus local workspace 2 of the current group
workgroups focus-next      # next/previous local workspace
workgroups move 2          # move the focused window there (or move-silent)
workgroups group II        # switch group by numeral or index (also: next / prev)
workgroups open            # open the picker panel
```

The buffer mapping is `system = base + local - 1`. Bases are stable: deleting a
group does not move the others, and a new group reuses the lowest free buffer.
The numeral follows list position, so it can change when a group is deleted.

Requires plugin API 54 (Noctalia 5.6.0) and `hyprctl` on PATH. The widget mirrors
the built-in `regular` and `minimal` pill styles; `focus_hint` and the `monitors`
filter are not implemented.
