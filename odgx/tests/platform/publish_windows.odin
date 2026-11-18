package platform_test

import win32 "core:sys/windows"
import "core:testing"
import "trellis:platform"
import "trellis:ui"

foreign import imm32 "system:Imm32.lib"

HIMC :: distinct rawptr

COMPOSITIONFORM :: struct {
	dwStyle:      win32.DWORD,
	ptCurrentPos: win32.POINT,
	rcArea:       win32.RECT,
}

CANDIDATEFORM :: struct {
	dwIndex:      win32.DWORD,
	dwStyle:      win32.DWORD,
	ptCurrentPos: win32.POINT,
	rcArea:       win32.RECT,
}

@(default_calling_convention = "system")
foreign imm32 {
	ImmGetContext :: proc(hwnd: win32.HWND) -> HIMC ---
	ImmReleaseContext :: proc(hwnd: win32.HWND, himc: HIMC) -> win32.BOOL ---
	ImmGetCompositionWindow :: proc(himc: HIMC, form: ^COMPOSITIONFORM) -> win32.BOOL ---
	ImmSetCompositionWindow :: proc(himc: HIMC, form: ^COMPOSITIONFORM) -> win32.BOOL ---
	ImmGetCandidateWindow :: proc(himc: HIMC, index: win32.DWORD, form: ^CANDIDATEFORM) -> win32.BOOL ---
}

// Where the input method of the window would put its windows; nil when the
// window has no input method.
Ime_Placement :: struct {
	composition: win32.POINT,
	candidates:  win32.RECT,
}

ime_placement :: proc(hwnd: win32.HWND) -> Maybe(Ime_Placement) {
	himc := ImmGetContext(hwnd)
	if himc == nil {return nil}
	defer ImmReleaseContext(hwnd, himc)
	composition: COMPOSITIONFORM
	candidates: CANDIDATEFORM
	ImmGetCompositionWindow(himc, &composition)
	ImmGetCandidateWindow(himc, 0, &candidates)
	return Ime_Placement{composition.ptCurrentPos, candidates.rcArea}
}

@(test)
publishing_the_same_state_twice_changes_nothing_the_second_time :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	testing.expect_value(t, ime_placement(f.hwnd), nil)

	// A text field with the caret at x 40, from y 8 to 24, at scale 1.25.
	out := ui.Window_Out{ime = {active = true, caret = {{40, 8}, {41, 24}}}}
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, ime_placement(f.hwnd), Ime_Placement{{50, 10}, {50, 10, 52, 30}})

	// Something else moves the composition window. The same state again leaves it there.
	himc := ImmGetContext(f.hwnd)
	elsewhere := COMPOSITIONFORM{dwStyle = 0x0002, ptCurrentPos = {1, 1}}
	ImmSetCompositionWindow(himc, &elsewhere)
	ImmReleaseContext(f.hwnd, himc)
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, ime_placement(f.hwnd), Ime_Placement{{1, 1}, {50, 10, 52, 30}})

	out.ime.caret = {{80, 8}, {81, 24}}
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, ime_placement(f.hwnd), Ime_Placement{{100, 10}, {100, 10, 102, 30}})

	out.ime = {}
	platform.window_publish(&f.p, f.w, &out)
	testing.expect_value(t, ime_placement(f.hwnd), nil)
}

@(test)
the_published_cursor_shows_over_the_client_area :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)

	out := ui.Window_Out{cursor = .Text}
	platform.window_publish(&f.p, f.w, &out)
	over_client := win32.LPARAM(win32.HTCLIENT | win32.WM_MOUSEMOVE << 16)
	testing.expect_value(t, win32.SendMessageW(f.hwnd, win32.WM_SETCURSOR, win32.WPARAM(uintptr(f.hwnd)), over_client), 1)
	testing.expect_value(t, win32.GetCursor(), win32.LoadCursorW(nil, win32.LPCWSTR(win32._IDC_IBEAM)))

	out.cursor = .Resize_EW
	platform.window_publish(&f.p, f.w, &out)
	win32.SendMessageW(f.hwnd, win32.WM_SETCURSOR, win32.WPARAM(uintptr(f.hwnd)), over_client)
	testing.expect_value(t, win32.GetCursor(), win32.LoadCursorW(nil, win32.LPCWSTR(win32._IDC_SIZEWE)))
}

// An input method that moves the caret inside an unchanged composition reports
// GCS_CURSORPOS alone. This window's context holds no composition, so the
// update reads as an empty one.
@(test)
a_caret_move_inside_the_composition_arrives_as_a_compose :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	out := ui.Window_Out{ime = {active = true, caret = {{40, 8}, {41, 24}}}}
	platform.window_publish(&f.p, f.w, &out)

	GCS_CURSORPOS :: 0x0080
	post(&f, win32.WM_IME_COMPOSITION, 0, GCS_CURSORPOS)
	expect_events(t, pump_events(&f), {ui.Ime_Event{kind = .Compose}})
}

@(test)
a_composition_starts_at_the_published_caret :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(&f, t) {return}
	defer fixture_close(&f)
	out := ui.Window_Out{ime = {active = true, caret = {{40, 8}, {41, 24}}}}
	platform.window_publish(&f.p, f.w, &out)

	himc := ImmGetContext(f.hwnd)
	elsewhere := COMPOSITIONFORM{dwStyle = 0x0002, ptCurrentPos = {1, 1}}
	ImmSetCompositionWindow(himc, &elsewhere)
	ImmReleaseContext(f.hwnd, himc)
	post(&f, win32.WM_IME_STARTCOMPOSITION)
	pump_events(&f)
	testing.expect_value(t, ime_placement(f.hwnd), Ime_Placement{{50, 10}, {50, 10, 52, 30}})
}
