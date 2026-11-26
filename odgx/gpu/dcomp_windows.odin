#+private
package gpu

import win32 "core:sys/windows"
import dxgi "vendor:directx/dxgi"

// DirectComposition, which Odin does not bind: the device, a target for a
// window, and a visual, with only the methods this package calls. A slot that
// is never called is a rawptr, so the methods after it keep their place in the
// table and cannot be called by mistake.
//
// The C++ header declares some methods twice, with a value and with an
// interface pointer. MSVC lays such overloads out in reverse order of
// declaration, so the interface-pointer form comes first in the table.

foreign import dcomp "system:Dcomp.lib"

@(default_calling_convention = "system")
foreign dcomp {
	// With no rendering device: a swap chain of any Direct3D device can be the
	// content of its visuals, so a window's visual outlives the device it started on.
	DCompositionCreateDevice2 :: proc(rendering_device: ^win32.IUnknown, iid: ^win32.IID, device: ^rawptr) -> win32.HRESULT ---
}

IDCompositionDevice_UUID := &win32.IID{0xC37EA93A, 0xE7AA, 0x450D, {0xB1, 0x6F, 0x97, 0x46, 0xCB, 0x04, 0x07, 0xF3}}

IDCompositionDevice :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDCompositionDevice_VTable,
}

IDCompositionDevice_VTable :: struct {
	using iunknown_vtable:    win32.IUnknown_VTable,
	Commit:                   proc "system" (this: ^IDCompositionDevice) -> win32.HRESULT,
	_WaitForCommitCompletion: rawptr,
	_GetFrameStatistics:      rawptr,
	CreateTargetForHwnd:      proc "system" (this: ^IDCompositionDevice, hwnd: win32.HWND, topmost: win32.BOOL, target: ^^IDCompositionTarget) -> win32.HRESULT,
	CreateVisual:             proc "system" (this: ^IDCompositionDevice, visual: ^^IDCompositionVisual) -> win32.HRESULT,
}

IDCompositionTarget :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDCompositionTarget_VTable,
}

IDCompositionTarget_VTable :: struct {
	using iunknown_vtable: win32.IUnknown_VTable,
	SetRoot:               proc "system" (this: ^IDCompositionTarget, visual: ^IDCompositionVisual) -> win32.HRESULT,
}

IDCompositionVisual :: struct #raw_union {
	#subtype iunknown: win32.IUnknown,
	using vtable:      ^IDCompositionVisual_VTable,
}

IDCompositionVisual_VTable :: struct {
	using iunknown_vtable:       win32.IUnknown_VTable,
	_SetOffsetX_animation:       rawptr,
	_SetOffsetX:                 rawptr,
	_SetOffsetY_animation:       rawptr,
	_SetOffsetY:                 rawptr,
	_SetTransform_object:        rawptr,
	// The matrix is passed by const reference.
	SetTransform:                proc "system" (this: ^IDCompositionVisual, transform: ^dxgi.MATRIX_3X2_F) -> win32.HRESULT,
	_SetTransformParent:         rawptr,
	_SetEffect:                  rawptr,
	_SetBitmapInterpolationMode: rawptr,
	_SetBorderMode:              rawptr,
	_SetClip_object:             rawptr,
	_SetClip_rect:               rawptr,
	SetContent:                  proc "system" (this: ^IDCompositionVisual, content: ^win32.IUnknown) -> win32.HRESULT,
}
