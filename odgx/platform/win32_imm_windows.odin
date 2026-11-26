#+private
package platform

import win32 "core:sys/windows"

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

GCS_COMPSTR :: 0x0008
GCS_CURSORPOS :: 0x0080
GCS_RESULTSTR :: 0x0800

CFS_POINT :: 0x0002
CFS_EXCLUDE :: 0x0080

ISC_SHOWUICOMPOSITIONWINDOW :: 0x8000_0000

IACE_DEFAULT :: 0x0010

@(default_calling_convention = "system")
foreign imm32 {
	ImmGetContext :: proc(hwnd: win32.HWND) -> HIMC ---
	ImmReleaseContext :: proc(hwnd: win32.HWND, himc: HIMC) -> win32.BOOL ---
	// Returns the size in bytes, or a negative error. With a nil buffer, only the size.
	ImmGetCompositionStringW :: proc(himc: HIMC, index: win32.DWORD, buffer: rawptr, buffer_bytes: win32.DWORD) -> win32.LONG ---
	ImmSetCompositionWindow :: proc(himc: HIMC, form: ^COMPOSITIONFORM) -> win32.BOOL ---
	ImmSetCandidateWindow :: proc(himc: HIMC, form: ^CANDIDATEFORM) -> win32.BOOL ---
	// A nil context with flags 0 turns the input method off for the window;
	// IACE_DEFAULT gives the window its default context back.
	ImmAssociateContextEx :: proc(hwnd: win32.HWND, himc: HIMC, flags: win32.DWORD) -> win32.BOOL ---
}
