package task

import "core:slice"
import "core:strings"
import d3dc "vendor:directx/d3d_compiler"

// Compiles one entry point of an HLSL source to DXBC with d3dcompiler_47.dll.
// On failure, `message` holds the compiler's diagnostics.
compile_hlsl :: proc(source: []u8, name, entry, profile: cstring, allocator := context.allocator) -> (code: []u8, message: string, ok: bool) {
	flags := d3dc.D3DCOMPILE{.ENABLE_STRICTNESS, .OPTIMIZATION_LEVEL3, .WARNINGS_ARE_ERRORS}
	blob, errors: ^d3dc.ID3DBlob
	hr := d3dc.Compile(raw_data(source), len(source), name, nil, nil, entry, profile, transmute(u32)flags, 0, &blob, &errors)
	if errors != nil {
		message = strings.clone(string((cast([^]u8)errors->GetBufferPointer())[:errors->GetBufferSize()]), allocator)
		errors->Release()
	}
	if hr < 0 || blob == nil {
		return nil, message, false
	}
	defer blob->Release()
	return slice.clone((cast([^]u8)blob->GetBufferPointer())[:blob->GetBufferSize()], allocator), message, true
}
