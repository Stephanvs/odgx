package ui

// Animation and paint run once per frame, after the final build pass.

// Steps every registered box's fades toward their targets with real elapsed
// time (cx.dt), not 1/refresh rate:
//
//   hot target    = the box is in the post-layout hover stack, has Hover or
//                   Click, and modality is Pointer
//   active target = ix.held[.Left] == id
//   focus target  = ix.focused == id && ix.focus_visible
//   open target   = 1 while an overlay is open
//   t += (target - t) * (1 - exp2(-cx.dt / tau)),  tau = theme.metrics.hover_fade_ms
//   snap when |target - t| < 0.01
//
// A box in its first frame starts settled (t = target), so a new box never
// requests frames; RAD marks every new box as animating. Returns true while
// any value is still moving. A blinking caret is a timer (Next_Frame.deadline_ns),
// not an animation, and stops after theme.metrics.caret_blink_timeout_ms of no input.
@(private)
animate :: proc(cx: ^Context) -> bool {
	unimplemented()
}

// What a built-in widget asks paint to draw beyond its box's style. A tagged
// union instead of a draw callback: paint switches on it, and adding a variant
// makes the compiler point at the switch.
Decoration :: union {
	Edit_Decoration,
	Scrollbar_Decoration,
	Keycap_Decoration,
	Chrome_Glyph,
}

// The glyphs the framework's own widgets need, drawn from Line and Rect
// instances at the box's center in the box's text color, one physical pixel
// wide. They need no font, so a window's controls render even when an
// application ships no icon font.
Chrome_Glyph :: enum u8 {
	Close, // two diagonals: tab close, the window's close button
	Minimize, // one horizontal line
	Maximize, // a square outline
	Restore, // two offset square outlines
	Chevron_Right,
	Chevron_Down,
	Check,
}

Edit_Decoration :: struct {
	caret:         int, // byte offsets into the label
	anchor:        int,
	compose:       [2]int, // IME composition range, underlined
	scroll_x:      f32,
	caret_visible: bool, // blink phase, decided from time in the build
	placeholder:   bool, // the label is the placeholder: paint it muted
}

Scrollbar_Decoration :: struct {
	vertical: bool,
	offset:   f32, // content px scrolled
	extent:   f32, // content length
	viewport: f32,
	visible:  f32, // 0..1: Zed's scrollbars fade out when idle
}

Keycap_Decoration :: struct {} // draws the label as key caps (ui.keybinding)

// Emits the frame's draw.List from the final pass, in paint order: layer by
// layer, each layer's tree in pre-order. Converts logical px to physical with
// the window scale and snaps rect edges to whole pixels so 1 px borders stay
// 1 px at 100%, 125%, and 150%.
//
// Per box:
//   clip    draw.push_clip(snap(b.clip * scale)); equal neighbors share an index
//   shadows from style.elevation: theme.metrics.raised_shadows or modal_shadows
//   fill    bg, mixed toward hover.bg by hot_t, toward active.bg by active_t,
//           toward focused.border by focus_t; one Rect instance with border,
//           radius, and Border_* flags from style.sides
//   label   text glyphs: text.glyph_key_for at the physical size and pen x, then
//           text.glyph; Deferred sets f.deferred_glyphs (the frame asks for
//           another, and the text completes there), Failed skips the glyph for
//           good and is reported in the trace. Truncate with "…" when the run
//           overflows and wrap is off; one line per Frame.lines entry when wrapped.
//   limits  draw.push returns false at max_instances: record Limit.Instances in
//           f.over_limit and stop emitting; the frame shows what fit.
//   decoration (caret, selection, composition underline, scrollbar, key caps,
//           chrome glyphs)
//   canvas  splice the recording: its instances with their xforms composed with
//           the canvas origin and the scale, its retained draws as Cmd_Retained,
//           all clipped to the canvas
//
// The hash that decides `present` covers everything emitted here.
@(private)
paint :: proc(cx: ^Context) {
	unimplemented()
}
