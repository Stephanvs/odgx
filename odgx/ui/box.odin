package ui

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import "odgx:text"

// ---------------------------------------------------------------------------
// Style. One flat struct; a call site writes it as a literal with only the
// fields it needs. Every field's zero value is its default, because Odin
// structs have no field initializers.
// ---------------------------------------------------------------------------

Size_Kind :: enum u8 {
	Fit, // the content's size (text width, or children plus padding and gaps)
	Fixed, // value logical px
	Grow, // a share of the parent's leftover space, weighted by value
	Percent, // value (0..1) of the parent's content box
}

// The zero Size is Fit with no limits. max == 0 means unbounded.
Size :: struct {
	kind:  Size_Kind,
	value: f32,
	min:   f32,
	max:   f32,
}

// The way a box's children flow.
//
// A row that wraps is a value of the direction and not a flag beside it, so a
// column that wraps cannot be written. Its lines would break by the heights of
// its children, and layout solves every width before any height.
Direction :: enum u8 {
	Row,
	Column,
	// A row that starts a new line with the child that would pass the box's
	// inner width. `gap` separates the children of a line and `line_gap` the
	// lines, which stack from the top. Each line is as tall as its tallest
	// child with its margins, and `justify`, Grow, `align`, and `align_self`
	// work in each line on its own.
	//
	// The row breaks at a width that something else decides: its own Size, or
	// its parent. Its Fit width is that of one line that holds every child, so
	// under a parent that fits its content it never breaks. A child wider than
	// the row has a line to itself, and shrinks toward its minimum as it would
	// in a Row. A Percent child takes its share of the row's inner width, and
	// lines break on that. A floating child is in no line.
	Row_Wrap,
}

Align :: enum u8 {
	Start,
	Center,
	End,
	Stretch,
} // cross axis

// Where the space that is left along the flow goes. `gap` is taken first, so
// in every mode it is the least distance between two children. The three
// Space modes spread space only while some is left: children that overflow
// start where Start puts them. In a wrapping row each line spreads its own.
Justify :: enum u8 {
	Start,
	Center,
	End,
	Space_Between, // equal shares between the children, none before the first and none after the last
	Space_Around, // a share around each child: a whole one between two children, half a one before the first and after the last
	Space_Evenly, // equal shares before the first child, between the children, and after the last
} // main axis

// Where a label's lines sit across its box (Style.text_align). Start and End
// follow the reading direction of each line: a line whose clusters fall reads
// right to left, so it starts at the box's right edge. A line of one cluster
// reads left to right. Text that mixes directions in one line is not
// supported (see package text).
Text_Align :: enum u8 {
	Start,
	Center,
	End,
}

Side :: enum u8 {
	Top,
	Right,
	Bottom,
	Left,
}
Sides :: distinct bit_set[Side; u8] // empty = all four

Edges :: distinct [4]f32 // top, right, bottom, left; logical px

// What hover, press, and focus change. Paint only, never layout: the type has
// no size or spacing fields, so a hover can never move the box it is over.
// That is what lets the core pick these looks after layout from the pointer's
// current position, so they never lag a frame.
Paint_Delta :: struct {
	bg:         Maybe(Color),
	border:     Maybe(Color),
	text_color: Maybe(Color),
}

Style :: struct {
	using properties: Style_Properties,
	shadows: []Shadow, // copied into the frame when the box opens
}

Style_Properties :: struct {
	// Layout. The order of these fields is deliberate. align_self, aspect, and
	// line_gap sit in room the struct had to spare, and aspect sits beside
	// `align`, among the fields that layout reads of every box. Layout visits
	// every box of a frame several times: with boxes 8 bytes larger it once
	// measured a tenth slower over 10,000 boxes. The paint fields below made a
	// box 16 bytes larger and layout measured no slower, since none of them
	// sits among the fields that layout reads.
	w, h:       Size,
	dir:        Direction,
	gap:        f32, // between neighboring children along the flow: in a Row_Wrap, between the children of a line
	pad:        Edges,
	margin:     Edges, // outside an in-flow child's rect; adjoining margins add. Around a pinned box it adds to the insets (see Float_Pin)
	align:      Align,
	justify:    Justify,
	// This box's own place across its parent's flow, in place of the parent's
	// `align`. nil (the zero value) = the parent's. Start can be asked for
	// here, also under a parent that centers or stretches. Under a Row_Wrap
	// it places the box inside its line. A floating box does not use it.
	align_self: Maybe(Align),
	// Width over height: 2 is twice as wide as tall. Zero or less = none.
	// One axis then follows the other:
	//   height Fit, Grow, or Percent   the height is the box's final width
	//                                  over the ratio, whatever the kind of
	//                                  the width. The kind of the height is
	//                                  not used
	//   width Fit, height Fixed        the width is the height times the ratio
	//   any other width, height Fixed  both are decided, and the ratio does
	//                                  nothing
	// The parent neither grows, shrinks, nor stretches the axis that follows,
	// and gives it no Percent. Its own min and max still bound it, so the
	// ratio gives way to them. What the box holds does not change that axis:
	// content that needs more room overflows. A floating box keeps its ratio
	// as well: two pinned edges do not span the axis that follows, and a
	// Float_Beside does not stretch it. Only Float_Fill_Window, a modal's
	// backdrop, fills the window whatever the ratio.
	aspect:     f32,
	float:      Float, // where the box sits out of the flow; nil = in the flow (see Float)
	line_gap:   f32, // between the lines of a Row_Wrap. A box that does not wrap has one line and does not use it
	clip:       bool, // clip descendants to this box
	// Paint. Here and among the text fields, those of one byte come before
	// those of four, so that no padding sits between them: four corners, an
	// opacity, and three text fields made a Style 16 bytes larger, not 24.
	bg:         Color, // zero = no background
	border:     Maybe(Color), // nil uses the window border color
	sides:      Sides,
	cursor:     Cursor,
	border_w:   f32,
	// The corners, in logical px: top left, top right, bottom right, bottom
	// left. `radius = 6` rounds all four. The fill, the border, and every
	// shadow follow them. A corner is never rounded past half the box's
	// shorter side. Children are clipped to the box's rect, not to its
	// rounded corners.
	radius:     Corners,
	// How opaque the box and everything inside it paint, from 0 to 1. nil
	// (the zero value) is 1; 0 must be written. It multiplies down the tree,
	// with the fade of an overlay that is opening, into the alpha of every
	// instance the box and its descendants draw, retained layers on a canvas
	// included, each once. So children that overlap show through each other,
	// as in GPUI: a box is not drawn alone and then faded as a whole. Paint
	// only: a box at 0 is laid out, hovered, and clicked as before.
	opacity:    Maybe(f32),
	// Text, for labels and icons. Not inherited: zero means the theme default.
	text_size:  f32,
	font:       text.Font,
	text_color: Maybe(Color), // nil uses the window text or icon color
	// Where a label's lines sit across its box. Each line is placed on its
	// own, wrapped or not, by the advance it shows. A truncated line shows its
	// ellipsis, and a wrapped line leaves out the whitespace that hangs at its
	// end. A line wider than the box starts at the box's start edge.
	text_align: Text_Align,
	// A line under or through a label's text, in its text color, under each
	// line on its own and across the advance it shows (see text_align). A
	// truncated line's rule runs under its ellipsis. With size P = text_size
	// times the window scale and the primary face's ascent A and descent D at
	// P, in whole target px: the rule is t = max(1, round(P / 14)) tall, an
	// underline's top is max(1, round(D / 3)) under the baseline, and a
	// strikethrough's top is round(baseline - A / 3 - t / 2).
	underline:     bool,
	strikethrough: bool,
	wrap:       bool, // a label's own text: wrap it at the box width instead of truncating it with an ellipsis. A box wraps its children with dir = .Row_Wrap
	// Interaction looks. A container with a hover or active look senses Hover.
	// Inside a button, decorative children use the button's interaction state.
	hover:      Paint_Delta,
	active:     Paint_Delta,
	focused:    Paint_Delta,
}

px :: proc(v: f32) -> Size {
	return {kind = .Fixed, value = v}
}

grow :: proc(weight: f32 = 1, min: f32 = 0, max: f32 = 0) -> Size {
	return {kind = .Grow, value = weight, min = min, max = max}
}

pct :: proc(fraction: f32) -> Size {
	return {kind = .Percent, value = fraction}
}

fit :: proc(min: f32 = 0, max: f32 = 0) -> Size {
	return {kind = .Fit, min = min, max = max}
}

pad_all :: proc(v: f32) -> Edges {
	return {v, v, v, v}
}

pad_xy :: proc(x, y: f32) -> Edges {
	return {y, x, y, x}
}

// ---------------------------------------------------------------------------
// Boxes.
// ---------------------------------------------------------------------------

Box_Index :: distinct u32 // into Frame.boxes; 0 = the nil box

// Semantic role. Drives tests (uitest.find), and is the seed of an
// accessibility tree: role, name, focus, and actions already exist per frame.
Role :: enum u8 {
	None,
	Window,
	Group,
	Label,
	Icon,
	Button,
	Text_Field,
	List,
	List_Item,
	Tab_List,
	Tab,
	Menu,
	Menu_Item,
	Dialog,
	Tooltip,
	Title_Bar,
	Canvas,
	Scroll_View,
	Checkbox,
	Switch,
	Slider,
	Radio_Group,
	Radio,
	Listbox,
	Option,
	Combobox,
	Disclosure,
	Progress_Bar,
	Image, // a picture (ui.picture): a leaf, named for a screen reader or left decorative
}

// What a box responds to. Recorded into the frame's hit boxes, which route the
// next frame's input.
Sense :: enum u8 {
	Hover,
	Click,
	Drag,
	Drop, // takes a drag that is released over it. Set by drop_target, which also records the kinds the box takes
	Scroll,
	Focus, // a tab stop
	Text_Input, // receives text and IME composition while focused
	Block, // stops the pointer: nothing under this box sees hover or presses
	Window_Drag,
	Window_Minimize,
	Window_Maximize,
	Window_Close,
}
Senses :: distinct bit_set[Sense; u16]

DEFAULT_SENSES :: Senses{.Hover, .Click}

Box_Flag :: enum u8 {
	Dispatch, // a node on the action path: has a key context, is focusable, or is a focus scope
	Focus_Scope, // Tab cycles inside; modals
	Dismiss_Outside, // a press outside this overlay's subtree closes it
	Disabled,
	Selected,
	Scroll_X, // the box moves its content by a sideways scroll. With either Scroll flag, as for a box that layout scrolls, its Scroll_Room says where a scroll can still go
	Scroll_Y, // the box moves its content by a vertical scroll. One that layout scrolls only sideways (a row of tabs) moves sideways by it
	Checked,
	Expanded,
	Highlighted,
	Indeterminate, // a progress bar with no current value
	Thumb, // a thumb that scroll_view built: layout gives it its length and its place along its axis, and hides it while nothing overflows there. Set by scroll_view only
	Drag_Preview, // the preview of a drag: it shows at once, where the box an overlay opens with fades in. Set by drag_preview only
}
Box_Flags :: distinct bit_set[Box_Flag; u16]

// Where a box sits when it leaves the flow: Style.float. A tagged union: each
// placement is its own variant and carries only what that placement needs, so
// there is no anchor to forget on a point placement and no point to ignore on
// a scrim. nil (the zero value) = in flow.
//
// Every floating box, whatever the variant:
//   - takes no room in its parent's flow and is left out of its parent's
//     measured size;
//   - is laid out in the same layout as its parent, so it never lags a frame;
//   - paints and takes the pointer in tree order among its siblings, and
//     inherits its parent's clip (an overlay's parent is its layer's root,
//     whose clip is the window);
//   - sizes itself by its own Style. Percent and Grow are taken of the
//     parent's rect for Float_Pin and of the window for every other variant.
//
// An overlay widget (context_menu, modal, tooltip, select_listbox) writes the
// placement it is given into its box's style, in place of whatever `float` the
// style it is given holds. A modal's backdrop always fills the window.
Float :: union {
	Float_At_Point,
	Float_Below,
	Float_Window_Top_Center,
	Float_Fill_Window,
	Float_Pin,
	Float_Beside,
}

// Top-left at `point`, flipped or clamped to stay in the window.
Float_At_Point :: struct {
	point: Logical, // window space
}

// Under the rect of `anchor`, with their left edges in line. When it would
// pass the window's bottom it goes above the anchor, whether or not it fits
// there, and is then moved back inside the window. The anchor follows the rule
// written on Float_Beside.
Float_Below :: struct {
	anchor: Id,
}

// Modals: centered, one fifth down.
Float_Window_Top_Center :: struct {}

// A modal's scrim.
Float_Fill_Window :: struct {}

// Pinned inside the parent's rect by insets from the parent's edges, in
// logical px. A nil inset (the zero value) leaves that edge free. Any number
// pins it, zero and negative numbers included: a badge at
// {top = -4, right = -4} reaches across the parent's corner.
//
// Per axis:
//   both edges pinned  the box spans the space between them, and the kind of
//                      its Size on that axis is not used
//   one edge pinned    that edge of the box sits at the inset, and its Size
//                      gives its length: Fit = its content, Fixed, Percent of
//                      the parent's rect, Grow = up to the parent's other edge
//   no edge pinned     the box is centered in the parent, and its Size gives
//                      its length as above, where Grow spans the parent
//
// An inset places the outer edge of the box's margin, so a margin adds to the
// inset on its side, and two pinned edges span what is left between the
// margins, never less than zero. A growing box stops its margin short of the
// parent's other edge, and a centered one is centered in what its margins
// leave. The min and max of the Size then bound the length, and where they
// disagree the minimum wins. A box that comes out longer or shorter than the
// space between two pinned edges keeps its left (or top) edge in place, so it
// may pass the other one.
//
// Insets are measured from the parent's rect, not from inside its padding, and
// do not move with the parent's scroll offset: a pinned box stays where it is
// while the content scrolls under it. It is never flipped or moved back into
// the window.
Float_Pin :: struct {
	top, right, bottom, left: Maybe(f32),
}

// Outside the rect of the box `anchor`, on `side`, `gap` px away from it, and
// aligned along that side: Start lines up the left (or top) edges, Center
// centers the box on the anchor, End lines up the right (or bottom) edges, and
// Stretch starts where the anchor does and makes the box as long as that side
// of the anchor (a listbox as wide as its trigger). Stretch takes the place of
// the kind of the box's Size on that axis, and the Size's min and max still
// bound the length.
//
// When the box does not fit in the window on `side` and the opposite side has
// more room, it goes there. Then it is moved back inside the window.
//
// The anchor needs its rect by the time the box is placed. Layout places boxes
// layer by layer, and inside a layer in the order they are built, so an anchor
// in a lower layer, or one built before the box in the same layer, has it. A
// box whose anchor has no rect yet, or is not built in this frame at all, goes
// to the window's top left corner, and a checking build reports it as an
// Unanchored_Float.
Float_Beside :: struct {
	anchor: Id,
	side:   Side,
	align:  Align,
	gap:    f32,
}

Canvas_Index :: distinct u32 // into Frame.canvases; 0 = not a canvas

// One box of one frame. Lives in the frame arena; links are indices, so a
// frame can be dumped, compared, and read back two frames later without
// pointer chasing.
Box :: struct {
	id:          Id,
	parent:      Box_Index,
	first:       Box_Index,
	last:        Box_Index,
	next:        Box_Index,
	layer:       u8, // 0 = base; overlays sit one layer above the scope that opened them
	role:        Role,
	senses:      Senses,
	flags:       Box_Flags,
	// The axes on which layout scrolls this box (scroll_view, tab_bar). On
	// them its children keep their measured sizes, and layout measures what
	// the box shows, brings `scroll` inside it, moves it to show `reveal`,
	// and writes `scroll_room`. On the other axis such a box is not shifted
	// at all. Empty for every other box, a uniform_list included: its extent
	// is virtual, so it clamps itself. It sits here, with the links, because
	// layout asks every box for it.
	scrolls:     Axes,
	// Written by layout, for a child of a box whose `dir` is Row_Wrap: this
	// child starts a line. A line is the run of siblings from one such child
	// up to the next. Set in the widths pass, once the parent's width is
	// final, and false under any other parent and for a floating child, which
	// is in no line. What layout found and not what the build described: the
	// settle check does not compare it. It sits here, in a byte the links
	// left free.
	line_start:  bool,
	style:       Style,
	label:       string, // display text, copied into the frame arena
	name:        string, // accessible name; defaults to label
	range_value: Slider_Value, // slider or progress bounds; step is for sliders, value is absent when Indeterminate
	key_context: u64, // hashed context name; 0 = none
	canvas:      Canvas_Index,
	// The box inside this one that this frame's layout scrolls into view
	// (scroll_into_view, and a tab bar's selected tab); 0 = none. Read only
	// on a box with `scrolls`. A request and not a description: the settle
	// check does not compare it.
	reveal:      Box_Index,
	deco:        Decoration, // selection, caret, and composition for editable text
	slot:        ^Slot, // nil until the box registers; slots only move during eviction, after paint
	fade_from:   Box_Index, // parent inside control content, resolved to the interaction owner before paint
	assumed:     Logical, // size this box was built against (the last layout); 0 = none
	scroll:      Logical, // how far the widget that scrolls asks to shift the children. Copied in at build time from the caller's state, because layout runs after that state was handed back
	scroll_room: Scroll_Room, // the sides where content is still out of view. Written with `scroll` by a widget that scrolls itself (uniform_list), and by layout for a box with `scrolls`
	// Written by layout.
	rect:        Rect, // window space
	clip:        Rect,
	// For a box with `scrolls`: how far what it shows reaches from its top
	// left corner, unscrolled. That is its children in the flow at their final
	// sizes with their margins, and the box's padding after them, or whatever
	// a descendant shows past that. A descendant that clips counts as its own
	// rect, and a floating one does not count. Zero for every other box.
	content:     Logical,
	// The offset layout shifted the children by: `scroll` as it is, or for a
	// box with `scrolls`, `scroll` brought inside `content` and moved to show
	// `reveal`.
	scrolled:    Logical,
	run:         ^text.Shaped_Run, // the label's shaped text, from the shape cache: valid during this frame only, never read from `prev`
	lines:       [2]u32, // [first, end) into Frame.lines when wrapped
	loc:         runtime.Source_Code_Location,
}

// What happened to a box this frame. Computed from routing that ran before the
// build, so a container's signal is ready the moment it opens and its children
// can depend on it (`if row.hovered { show the row's buttons }`).
Signal :: struct {
	id:             Id,
	hovered:        bool, // under the pointer, nothing blocking above it
	pressed:        bool, // a primary press landed here this frame
	held:           bool, // the primary button is down and this box took the press
	clicked:        bool, // press and release here, or keyboard activation
	double_clicked: bool,
	right_clicked:  bool,
	dragging:       bool, // held and moved past the drag threshold; then no click
	drag_delta:     Logical, // pointer movement this frame while dragging, the moves just before the release included
	scroll:         Logical, // scroll routed here this frame. A wheel notch with Shift held arrives sideways, and a run over a box that scrolls both ways arrives along one axis (see Routed.scroll)
	pinch:          f32, // pinch routed here this frame, as a log2 zoom delta; 0 = none
	mods:           Mods, // modifier keys held now: Ctrl+scroll is a zoom on Windows touchpads
	focused:        bool,
	pointer:        Logical, // window space
	rect:           Rect, // where the last layout put this box (see below); zero until one has
}

// Which fields are input-derived, and so reported once. A frame that consumed
// input is built a second time before it is shown (see `frame`). In that second
// pass `pressed`, `clicked`, `double_clicked`, `right_clicked`, `drag_delta`,
// `scroll`, and `pinch` are all zero, so a handler never runs twice for one
// event. `held`, `dragging`, `focused`, `mods`, and `pointer` describe state,
// and are the same in both passes, except that `focused` follows the focus
// requests of the pass before (see Focus_Priority).
//
// `hovered` and `rect` come from the last layout: the previous frame's in the
// first pass, the first pass's in the second. Both come from the same layout,
// so `pointer - rect.min` is where the pointer is inside the box as it was
// hovered. A rect is an input to the build, like hover: a pass that laid a box
// with state out somewhere other than the rect its signal reported is not
// settled, and the build runs again against the new rect. So a box's first
// pass sees a zero rect, and the frame that is shown was built against the
// rect it shows. A box that first appears in the second pass is shown with a
// zero rect, and the frame asks for the next one, where it has its rect.

// Containers. Every container is an `if`: the deferred attribute closes the
// box when the `if` block ends, so a missing end cannot be written. They return
// true; the `if` is the scope.
//
//   if ui.div(cx, {...}) { children }

// A plain box. Direction from style (zero = Row).
@(deferred_in_out = _box_end)
div :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	return open_box(cx, style, .Group, {}, id, loc) != nil
}

// A row whose children are centered on the cross axis (Zed's h_flex).
// Start is the zero value of Align, so it cannot be asked for here; a row
// aligned to the start is a div. A style that says dir = .Row_Wrap keeps it:
// the row wraps, and each child is centered in its line.
@(deferred_in_out = _box_end)
h_flex :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	row := style
	if row.dir != .Row_Wrap {row.dir = .Row}
	if row.align == .Start {row.align = .Center}
	return open_box(cx, row, .Group, {}, id, loc) != nil
}

// A column (Zed's v_flex).
@(deferred_in_out = _box_end)
v_flex :: proc(cx: ^Context, style := Style{}, id: Id_Source = nil, loc := #caller_location) -> bool {
	column := style
	column.dir = .Column
	return open_box(cx, column, .Group, {}, id, loc) != nil
}

@(private)
_box_end :: proc(cx: ^Context, _: Style, _: Id_Source, _: runtime.Source_Code_Location, opened: bool) {
	if opened {close_box(cx)}
}

// Declares what the innermost open box responds to and returns its signal.
// Calling it again on the same box adds senses and returns the same signal.
// A box that never calls it (and has no hover or active look) is invisible to
// the pointer: plain containers never swallow clicks meant for what is under
// them. A box that senses Focus is a tab stop and starts a focus path, so it
// becomes a Dispatch box.
interact :: proc(cx: ^Context, senses := DEFAULT_SENSES) -> Signal {
	b := current_box(cx)
	register(cx, b)
	b.senses += senses
	if .Focus in senses {b.flags += {.Dispatch}}
	s := signal_for(cx, b.id)
	if s.pressed || s.clicked || s.right_clicked || s.drag_delta != 0 || s.scroll != 0 || s.pinch != 0 {cx.curr.consumed_input = true}
	return s
}

// Leaves. A label is text with no identity and no senses: it cannot be clicked
// and does not cost a state slot. Single-line labels truncate with an ellipsis
// unless style.wrap is set.
label :: proc(cx: ^Context, s: string, style := Style{}, loc := #caller_location) {
	b := add_box(cx, style, .Label, 0, loc)
	if b == nil {return}
	b.label = strings.clone(s, cx.curr.allocator)
}

// One glyph of the Icons font stack. A codepoint that no face in the stack
// covers draws nothing and keeps the icon's size, so an application without its
// icon font lays out the same.
//
// The box's label holds the codepoint, encoded in UTF-8.
icon :: proc(cx: ^Context, glyph: Icon, style := Style{}, loc := #caller_location) {
	b := add_box(cx, style, .Icon, 0, loc)
	if b == nil {return}
	bytes, n := utf8.encode_rune(rune(glyph))
	b.label = strings.clone(string(bytes[:n]), cx.curr.allocator)
}

// Grows along the parent's flow: across a row, down a column. In a wrapping
// row it takes the space that its line has left.
spacer :: proc(cx: ^Context, loc := #caller_location) {
	style: Style
	if main_axis(&current_box(cx).style) == 0 {style.w = grow()} else {style.h = grow()}
	add_box(cx, style, .None, 0, loc)
}

// Adds a decorative separator with the application's dimensions and paint.
divider :: proc(cx: ^Context, style: Style, loc := #caller_location) {
	add_box(cx, style, .None, 0, loc)
}

// Opens a box under the innermost open box. Shared by every container.
// Every container gets its Id here, from `id` or `loc` and the parent's Id: one
// hash, so ids are always structural and never depend on whether some call
// later in the block asked for state. Labels and icons get Id 0, except a
// styled_label with a link, which derives its own the same way.
//
// At max_boxes or max_depth the policy on Limits applies: in release builds the
// result is nil, the container returns false, and its `if` body, with the whole
// subtree, is skipped.
@(private)
open_box :: proc(cx: ^Context, style: Style, role: Role, flags: Box_Flags, id: Id_Source, loc: runtime.Source_Code_Location) -> ^Box {
	return open_box_with_id(cx, style, role, flags, id_derive(current_box(cx).id, id, loc), loc)
}

// open_box with an Id the caller derived. An overlay derives its Id from the
// box that opens it, before it moves to its layer's root, which every overlay
// of the layer shares.
//
// Focus following happens here: in the frame that answers a move of keyboard
// focus (Context.focus_moved_frame), the box that has focus asks the scroll
// views around it to show it, as a call to scroll_into_view inside it would.
// Like that call, it stops at a floating box. An overlay is given its
// placement only after it has opened, and it opens under its layer's root,
// where no view is around it to ask.
@(private)
open_box_with_id :: proc(cx: ^Context, style: Style, role: Role, flags: Box_Flags, id: Id, loc: runtime.Source_Code_Location) -> ^Box {
	if len(cx.stack) >= cx.limits.max_depth {
		limit_hit(cx, .Depth)
		return nil
	}
	b := add_box(cx, style, role, id, loc)
	if b == nil {return nil}
	b.flags = flags
	append(&cx.stack, Box_Index(len(cx.curr.boxes) - 1))
	if id == cx.ix.focused && cx.ix.focus_visible && cx.focus_moved_frame == cx.frame {scroll_into_view(cx)}
	if b.fade_from == 0 && (paint_delta_set(style.hover) || paint_delta_set(style.active)) {
		b.senses += {.Hover}
		register(cx, b)
	}
	return b
}

// Appends a box as the last child of the innermost open box, or returns nil at
// max_boxes.
@(private)
add_box :: proc(cx: ^Context, style: Style, role: Role, id: Id, loc: runtime.Source_Code_Location) -> ^Box {
	f := cx.curr
	if len(f.boxes) > cx.limits.max_boxes {
		limit_hit(cx, .Boxes)
		return nil
	}
	parent := cx.stack[len(cx.stack) - 1]
	index := Box_Index(len(f.boxes))
	if _, err := append(&f.boxes, Box{id = id, parent = parent, layer = f.boxes[parent].layer, role = role, style = style, loc = loc}); err != nil {
		limit_hit(cx, .Boxes)
		return nil
	}
	if len(style.shadows) > 0 {
		f.boxes[index].style.shadows = make([]Shadow, len(style.shadows), f.allocator)
		copy(f.boxes[index].style.shadows, style.shadows)
	}
	if last := f.boxes[parent].last; last != 0 {f.boxes[last].next = index} else {f.boxes[parent].first = index}
	f.boxes[parent].last = index
	#partial switch role {
	case .Group, .Label, .Icon, .None, .Canvas, .Image:
		CONTROL_ROLES :: bit_set[Role]{
			.Button, .Text_Field, .Tab, .List_Item, .Menu_Item, .Checkbox, .Switch, .Slider, .Radio, .Option, .Combobox, .Disclosure,
		}
		if f.boxes[parent].role in CONTROL_ROLES || f.boxes[parent].fade_from != 0 {
			f.boxes[index].fade_from = parent
		}
	}
	return &f.boxes[index]
}

@(private)
close_box :: proc(cx: ^Context) {
	ensure(len(cx.stack) > 1, "ui: a box was closed that was never opened")
	pop(&cx.stack)
}

@(private)
current_box :: proc(cx: ^Context) -> ^Box {
	return &cx.curr.boxes[cx.stack[len(cx.stack) - 1]]
}

@(private)
paint_delta_set :: proc(d: Paint_Delta) -> bool {
	return d.bg != nil || d.border != nil || d.text_color != nil
}

// Registers a box in the State_Table: claims its slot and checks for a
// duplicate Id this frame. Only boxes that need state register (senses, focus,
// scrolling, overlays), so layout-only boxes cost no slot and cannot collide.
// A duplicate asserts in debug builds at the second box's call site, with both
// call sites and the parent chain in the message, which points at the loop
// whose box needs an `id`.
//
// Release builds salt the second Id with its occurrence count and report
// nothing, so both boxes keep their own slot (see Id).
@(private)
register :: proc(cx: ^Context, b: ^Box) {
	if b.slot != nil {return}
	slot, duplicate := state_touch(&cx.state, b.id, cx.frame, u8(cx.pass), b.loc)
	if duplicate {
		when ODIN_DEBUG {
			panic(duplicate_message(cx, b, slot), b.loc)
		}
		base := b.id
		for n := 1; duplicate && n <= len(cx.state.slots); n += 1 {
			b.id = id_derive(base, n, {})
			slot, duplicate = state_touch(&cx.state, b.id, cx.frame, u8(cx.pass), b.loc)
		}
	}
	if slot == nil {
		limit_hit(cx, .Slots)
		return
	}
	b.slot = slot
}

// Both call sites and the chain of parents, innermost first, which points at
// the loop whose box needs an `id`.
@(private = "file")
duplicate_message :: proc(cx: ^Context, b: ^Box, first: ^Slot) -> string {
	sb := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&sb, "ODGX: duplicate id %x in one frame\n  first built at %v\n  again built at %v\n  inside", b.id, first.loc, b.loc)
	for p := b.parent; p != 0; p = cx.curr.boxes[p].parent {
		fmt.sbprintf(&sb, "\n    %v", cx.curr.boxes[p].loc)
	}
	fmt.sbprint(&sb, "\nGive the box built in a loop an id: ui.div(cx, style, id = i)")
	return strings.to_string(sb)
}

// The signal of `id` from cx.routed and the slot's latest rect.
@(private)
signal_for :: proc(cx: ^Context, id: Id) -> Signal {
	r := &cx.routed
	ix := &cx.ix
	s := Signal {
		id             = id,
		pressed        = r.pressed[.Left] == id,
		held           = ix.held[.Left] == id,
		clicked        = r.clicked[.Left] == id,
		double_clicked = r.clicked[.Left] == id && r.click_count == 2,
		right_clicked  = r.clicked[.Right] == id,
		mods           = ix.mods,
		focused        = ix.focused == id,
		pointer        = ix.pointer,
	}
	for hovered in r.hover[:r.hover_len] {
		if hovered == id {s.hovered = true}
	}
	s.dragging = s.held && ix.dragging[.Left]
	// The moves just before a release arrive in the release's frame, after the
	// drag has ended.
	if s.held || r.released[.Left] == id {s.drag_delta = r.drag_delta}
	if r.scroll_target == id {
		s.scroll = r.scroll
		s.pinch = r.pinch_log2
	}
	if slot := state_find(&cx.state, id); slot != nil {s.rect = slot.rect}
	return s
}
