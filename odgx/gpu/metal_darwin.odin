#+private
package gpu

import "core:image"
import "core:mem"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import "core:time"
import CA "vendor:darwin/QuartzCore"
import MTL "vendor:darwin/Metal"
import "odgx:draw"

// ui.metal, compiled by `tools/task shaders` on macOS. Nothing compiles at startup.
@(rodata)
SHADER_LIBRARY := #load("shaders/ui.metallib")

// The per-frame tables the vertex shader reads, at buffer indices 0, 1, and 2.
// The draw constants follow at index DRAW_CONSTANTS_INDEX.
Table :: enum {
	Instances,
	Clips,
	Xforms,
}

@(rodata)
TABLE_STRIDE := [Table]int {
	.Instances = size_of(draw.Instance),
	.Clips     = size_of(draw.Rect),
	.Xforms    = size_of(draw.Xform),
}

DRAW_CONSTANTS_INDEX :: 3

// draw.List holds at most this many clips and transforms.
TABLE_ENTRY_LIMIT :: 65_535

@(rodata)
ATLAS_FORMAT := [draw.Atlas_Kind]MTL.PixelFormat {
	.Mono  = .R8Unorm,
	.Color = .RGBA8Unorm,
}

TARGET_FORMAT :: MTL.PixelFormat.BGRA8Unorm

// The struct `Draw` of ui.metal, set with setVertexBytes before each draw.
Draw_Constants :: struct {
	target_size:         [2]f32,
	first_instance:      u32,
	retained:            b32, // a Cmd_Retained: retained_clip_xform replaces each instance's indices
	retained_clip_xform: u32, // clip in bits 0..15, xform in bits 16..31
	retained_opacity:    f32, // a Cmd_Retained's opacity, applied to each instance as draw.fade does
	_:                   [2]u32,
}
#assert(size_of(Draw_Constants) == 32)

// Everything here is reached from one thread at a time, as Device says.
//
// Ordering. The CPU writes the tables, the atlas pages, and the layer buffers
// in place, so before it writes it waits for the one command buffer it last
// committed. A draw already committed therefore never sees what is written
// after it, and an upload always lands before the draws that follow it. That
// is the order gpu.odin promises, at the cost of the CPU and the GPU working
// on two frames at once.
Metal_Device :: struct {
	device:   ^MTL.Device,
	queue:    ^MTL.CommandQueue,
	pipeline: ^MTL.RenderPipelineState,
	tables:   [Table]Table_Buffer,
	atlases:  [draw.Atlas_Kind]^MTL.Texture,
	// The command buffer committed last and not yet seen complete. Retained.
	in_flight: ^MTL.CommandBuffer,
	// A command buffer that ended in an error since the last call that reports
	// a Status: Metal's sign of a lost device.
	failed:    bool,
}

Table_Buffer :: struct {
	buffer:   ^MTL.Buffer,
	capacity: int, // elements
}

// One retained layer's instances, in shared memory and written in place.
Metal_Layer :: struct {
	buffer: ^MTL.Buffer,
}

Metal_Surface :: struct {
	layer:     ^CA.MetalLayer, // nil for an offscreen target; owned by the platform's view
	offscreen: ^MTL.Texture, // what render draws into when there is no layer
	// The texture of the drawable presented last, retained, which capture reads.
	// The layer keeps three drawables, so this one is not drawn into again
	// before two more frames are presented.
	presented: ^MTL.Texture,
}

_device_create_impl :: proc(d: ^Device) -> Error {
	NS.scoped_autoreleasepool()
	b := new(Metal_Device)
	if b == nil {return .Out_Of_Memory}
	d.backend = b
	lap := time.tick_now()
	err := Error.None
	b.device = MTL.CreateSystemDefaultDevice()
	// Metal has no software device. Both adapters are the system's GPU, and a
	// capture on it is what the goldens under golden/metal record.
	d.adapter = .Hardware
	if b.device == nil {err = .No_Adapter}
	if err == .None {
		b.queue = b.device->newCommandQueue()
		if b.queue == nil {err = .Device_Failed}
	}
	d.created_in[.Device] = time.tick_lap_time(&lap)
	if err == .None {err = create_pipeline(b)}
	d.created_in[.Pipeline] = time.tick_lap_time(&lap)
	if err == .None {err = create_tables(b, d.desc.max_instances)}
	d.created_in[.Buffers] = time.tick_lap_time(&lap)
	for kind in draw.Atlas_Kind {
		if err == .None {err = create_atlas(b, d, kind)}
	}
	d.created_in[.Atlases] = time.tick_lap_time(&lap)
	if err != .None {_device_destroy_impl(d)}
	return err
}

_device_destroy_impl :: proc(d: ^Device) {
	b := (^Metal_Device)(d.backend)
	if b == nil {return}
	finish_in_flight(b)
	for &atlas in b.atlases {release(&atlas)}
	for &table in b.tables {release(&table.buffer)}
	release(&b.pipeline)
	release(&b.queue)
	release(&b.device)
	free(b)
	d.backend = nil
}

create_pipeline :: proc(b: ^Metal_Device) -> Error {
	// A nil destructor makes dispatch copy the bytes.
	data := CF.dispatch_data_create(raw_data(SHADER_LIBRARY), len(SHADER_LIBRARY), nil, nil)
	if data == nil {return .Out_Of_Memory}
	defer CF.dispatch_release({_ddata = data})
	library, library_err := b.device->newLibraryWithData(data)
	if library == nil || library_err != nil {return .Shader_Failed}
	defer library->release()
	vertex := library->newFunctionWithName(NS.AT("vs_main"))
	fragment := library->newFunctionWithName(NS.AT("ps_main"))
	defer if vertex != nil {vertex->release()}
	defer if fragment != nil {fragment->release()}
	if vertex == nil || fragment == nil {return .Shader_Failed}

	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	defer desc->release()
	desc->setVertexFunction(vertex)
	desc->setFragmentFunction(fragment)
	color := desc->colorAttachments()->objectAtIndexedSubscript(0)
	color->setPixelFormat(TARGET_FORMAT)
	color->setBlendingEnabled(true)
	color->setSourceRGBBlendFactor(.One)
	color->setDestinationRGBBlendFactor(.OneMinusSourceAlpha)
	color->setSourceAlphaBlendFactor(.One)
	color->setDestinationAlphaBlendFactor(.OneMinusSourceAlpha)
	pipeline, pipeline_err := b.device->newRenderPipelineStateWithDescriptor(desc)
	if pipeline == nil || pipeline_err != nil {return .Shader_Failed}
	b.pipeline = pipeline
	return .None
}

create_tables :: proc(b: ^Metal_Device, max_instances: int) -> Error {
	capacity := [Table]int {
		.Instances = max_instances,
		.Clips     = TABLE_ENTRY_LIMIT,
		.Xforms    = TABLE_ENTRY_LIMIT,
	}
	for &table, kind in b.tables {
		table.buffer = b.device->newBufferWithLength(NS.UInteger(capacity[kind] * TABLE_STRIDE[kind]), {})
		if table.buffer == nil {return .Out_Of_Memory}
		table.capacity = capacity[kind]
	}
	return .None
}

create_atlas :: proc(b: ^Metal_Device, d: ^Device, kind: draw.Atlas_Kind) -> Error {
	page_size, pages := atlas_shape(d.desc, kind)
	desc := MTL.TextureDescriptor.alloc()->init()
	defer desc->release()
	desc->setTextureType(._2DArray)
	desc->setPixelFormat(ATLAS_FORMAT[kind])
	desc->setWidth(NS.UInteger(page_size))
	desc->setHeight(NS.UInteger(page_size))
	desc->setArrayLength(NS.UInteger(pages))
	desc->setUsage({.ShaderRead})
	b.atlases[kind] = b.device->newTextureWithDescriptor(desc)
	if b.atlases[kind] == nil {return .Out_Of_Memory}
	return .None
}

_surface_create_impl :: proc(d: ^Device, state: ^Surface_State) -> Error {
	b := (^Metal_Device)(d.backend)
	sb := new(Metal_Surface)
	if sb == nil {return .Out_Of_Memory}
	state.backend = sb
	err := Error.None
	switch t in state.target {
	case Offscreen_Target:
		state.presentation = .Offscreen
		err = create_offscreen_target(b, sb, state.size_px)
	case Metal_Layer_Target:
		// Core Animation composites the layer and scales its last frame to a
		// new size until the next one arrives: what .Composition promises.
		state.presentation = .Composition
		attach_layer(b, sb, (^CA.MetalLayer)(t.layer), state.size_px)
	case Hwnd_Target, Gl_Target:
		err = .Surface_Failed
	}
	if err != .None {_surface_destroy_impl(d, state)}
	return err
}

attach_layer :: proc(b: ^Metal_Device, sb: ^Metal_Surface, layer: ^CA.MetalLayer, size_px: [2]i32) {
	sb.layer = layer
	sb.layer->retain()
	layer->setDevice(b.device)
	layer->setPixelFormat(TARGET_FORMAT)
	// capture reads the presented drawable, so drawables may not be render-only.
	layer->setFramebufferOnly(false)
	layer->setMaximumDrawableCount(3)
	layer->setDrawableSize({f64(size_px.x), f64(size_px.y)})
}

// The window's layer goes on showing the old device's last frame until the
// new surface presents, because Core Animation shows a layer's last drawable
// until another is presented. So a move is the same layer, drawn by the new
// device from its next frame on.
_surface_move_impl :: proc(from: ^Device, old: ^Surface_State, to: ^Device, state: ^Surface_State) -> Error {
	sb := new(Metal_Surface)
	if sb == nil {return .Out_Of_Memory}
	state.backend = sb
	attach_layer((^Metal_Device)(to.backend), sb, (^Metal_Surface)(old.backend).layer, state.size_px)
	return .None
}

_surface_destroy_impl :: proc(d: ^Device, state: ^Surface_State) {
	b := (^Metal_Device)(d.backend)
	sb := (^Metal_Surface)(state.backend)
	if sb == nil {return}
	finish_in_flight(b)
	release(&sb.presented)
	release(&sb.offscreen)
	release(&sb.layer)
	free(sb)
	state.backend = nil
}

_surface_resize_impl :: proc(d: ^Device, state: ^Surface_State, size_px: [2]i32) -> Status {
	b := (^Metal_Device)(d.backend)
	sb := (^Metal_Surface)(state.backend)
	release(&sb.presented)
	if sb.layer != nil {
		sb.layer->setDrawableSize({f64(size_px.x), f64(size_px.y)})
		return .Ok
	}
	finish_in_flight(b)
	release(&sb.offscreen)
	return .Ok if create_offscreen_target(b, sb, size_px) == .None else .Device_Lost
}

create_offscreen_target :: proc(b: ^Metal_Device, sb: ^Metal_Surface, size_px: [2]i32) -> Error {
	desc := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(TARGET_FORMAT, NS.UInteger(size_px.x), NS.UInteger(size_px.y), false)
	desc->setUsage({.RenderTarget, .ShaderRead})
	desc->setStorageMode(.Private)
	sb.offscreen = b.device->newTextureWithDescriptor(desc)
	if sb.offscreen == nil {return .Out_Of_Memory}
	return .None
}

_upload_impl :: proc(d: ^Device, list: ^draw.List) -> Status {
	b := (^Metal_Device)(d.backend)
	if len(list.uploads) > 0 {finish_in_flight(b)}
	for u in list.uploads {
		if u.rect.z == 0 || u.rect.w == 0 {continue}
		region := MTL.Region {
			origin = {NS.UInteger(u.rect.x), NS.UInteger(u.rect.y), 0},
			size   = {NS.UInteger(u.rect.z), NS.UInteger(u.rect.w), 1},
		}
		b.atlases[u.atlas]->replaceRegion(region, 0, NS.UInteger(u.page), raw_data(u.pixels), NS.UInteger(u.stride), 0)
	}
	return take_failure(b)
}

_layer_create_impl :: proc(d: ^Device, state: ^Layer_State) -> Status {
	b := (^Metal_Device)(d.backend)
	layer := new(Metal_Layer)
	if layer == nil {return .Device_Lost}
	state.backend = layer
	layer.buffer = b.device->newBufferWithLength(NS.UInteger(max(state.capacity, 1) * size_of(draw.Instance)), {})
	return .Ok if layer.buffer != nil else .Device_Lost
}

_layer_destroy_impl :: proc(d: ^Device, state: ^Layer_State) {
	layer := (^Metal_Layer)(state.backend)
	if layer == nil {return}
	finish_in_flight((^Metal_Device)(d.backend))
	release(&layer.buffer)
	free(layer)
	state.backend = nil
}

_layer_write_impl :: proc(d: ^Device, state: ^Layer_State, first: int, instances: []draw.Instance) -> Status {
	b := (^Metal_Device)(d.backend)
	layer := (^Metal_Layer)(state.backend)
	finish_in_flight(b)
	contents := ([^]draw.Instance)(layer.buffer->contents())
	copy(contents[first:][:len(instances)], instances)
	return take_failure(b)
}

_render_impl :: proc(d: ^Device, state: ^Surface_State, list: ^draw.List) -> Status {
	NS.scoped_autoreleasepool()
	b := (^Metal_Device)(d.backend)
	sb := (^Metal_Surface)(state.backend)
	finish_in_flight(b)
	if status := take_failure(b); status != .Ok {return status}

	instance_count := min(len(list.instances), b.tables[.Instances].capacity)
	write_table(b, .Instances, mem.slice_to_bytes(list.instances[:instance_count]))
	write_table(b, .Clips, mem.slice_to_bytes(list.clips[:min(len(list.clips), b.tables[.Clips].capacity)]))
	write_table(b, .Xforms, mem.slice_to_bytes(list.xforms[:min(len(list.xforms), b.tables[.Xforms].capacity)]))

	target := sb.offscreen
	drawable: ^CA.MetalDrawable
	if sb.layer != nil {
		drawable = sb.layer->nextDrawable()
		// No drawable within the layer's timeout: nothing on screen to draw into.
		if drawable == nil {return .Occluded}
		target = drawable->texture()
	}

	pass := MTL.RenderPassDescriptor.renderPassDescriptor()
	attachment := pass->colorAttachments()->objectAtIndexedSubscript(0)
	attachment->setTexture(target)
	attachment->setLoadAction(.Clear)
	attachment->setStoreAction(.Store)
	alpha := f64(list.clear.a) / 255
	attachment->setClearColor({f64(list.clear.r) / 255 * alpha, f64(list.clear.g) / 255 * alpha, f64(list.clear.b) / 255 * alpha, alpha})

	commands := b.queue->commandBuffer()
	if commands == nil {return .Device_Lost}
	encoder := commands->renderCommandEncoderWithDescriptor(pass)
	if encoder == nil {return .Device_Lost}
	encoder->setRenderPipelineState(b.pipeline)
	encoder->setViewport({0, 0, f64(state.size_px.x), f64(state.size_px.y), 0, 1})
	for table, kind in b.tables {encoder->setVertexBuffer(table.buffer, 0, NS.UInteger(kind))}
	for atlas, kind in b.atlases {encoder->setFragmentTexture(atlas, NS.UInteger(kind))}

	target_size := [2]f32{f32(state.size_px.x), f32(state.size_px.y)}
	for cmd in list.cmds {
		switch c in cmd {
		case draw.Cmd_Instances:
			first := int(c.first)
			count := min(int(c.count), instance_count - first)
			if count <= 0 {continue}
			constants := Draw_Constants {
				target_size    = target_size,
				first_instance = c.first,
			}
			encoder->setVertexBytes(&constants, size_of(constants), DRAW_CONSTANTS_INDEX)
			encoder->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(count))
		case draw.Cmd_Retained:
			layer := synced_layer(d, c.layer)
			if layer == nil {continue}
			count := min(int(c.count), layer.capacity - int(c.first))
			if count <= 0 {continue}
			constants := Draw_Constants {
				target_size         = target_size,
				first_instance      = c.first,
				retained            = true,
				retained_clip_xform = u32(c.clip) | u32(c.xform) << 16,
				retained_opacity    = c.opacity,
			}
			encoder->setVertexBytes(&constants, size_of(constants), DRAW_CONSTANTS_INDEX)
			encoder->setVertexBuffer((^Metal_Layer)(layer.backend).buffer, 0, NS.UInteger(Table.Instances))
			encoder->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(count))
			encoder->setVertexBuffer(b.tables[.Instances].buffer, 0, NS.UInteger(Table.Instances))
		}
	}
	encoder->endEncoding()

	if drawable == nil {
		commit(b, commands)
		return .Ok
	}
	release(&sb.presented)
	sb.presented = target
	sb.presented->retain()
	if sb.layer->presentsWithTransaction() {
		// During a live resize the frame must reach the screen in the same Core
		// Animation transaction as the window's new size, or the window shows an
		// edge of the wrong size for a frame.
		commit(b, commands)
		commands->waitUntilScheduled()
		drawable->present()
	} else {
		commands->presentDrawable(drawable)
		commit(b, commands)
	}
	return .Ok
}

write_table :: proc(b: ^Metal_Device, table: Table, bytes: []u8) {
	if len(bytes) == 0 {return}
	mem.copy(b.tables[table].buffer->contents(), raw_data(bytes), len(bytes))
}

commit :: proc(b: ^Metal_Device, commands: ^MTL.CommandBuffer) {
	commands->retain()
	commands->commit()
	b.in_flight = commands
}

// Waits for the command buffer committed last, and notes whether it failed.
finish_in_flight :: proc(b: ^Metal_Device) {
	if b.in_flight == nil {return}
	b.in_flight->waitUntilCompleted()
	if b.in_flight->status() == .Error {b.failed = true}
	when SIMULATE_DEVICE_LOSS {
		if simulated_command_failures > 0 {
			simulated_command_failures -= 1
			b.failed = true
		}
	}
	release(&b.in_flight)
}

// What a failed command buffer since the last report means for a Status: the
// device is lost, and the host recreates it.
take_failure :: proc(b: ^Metal_Device) -> Status {
	if !b.failed {return .Ok}
	b.failed = false
	return .Device_Lost
}

_capture_impl :: proc(d: ^Device, state: ^Surface_State, allocator := context.allocator) -> (image.Image, Error) {
	NS.scoped_autoreleasepool()
	b := (^Metal_Device)(d.backend)
	sb := (^Metal_Surface)(state.backend)
	source := sb.offscreen if sb.layer == nil else sb.presented
	if source == nil {return {}, .No_Frame}
	width, height := int(source->width()), int(source->height())
	row_bytes := width * 4
	readback := b.device->newBufferWithLength(NS.UInteger(row_bytes * height), {})
	if readback == nil {return {}, .Out_Of_Memory}
	defer readback->release()

	// The frame to read may have failed on the GPU. As on Direct3D, where every
	// call fails once the device is removed, the loss stays for the next render.
	finish_in_flight(b)
	if b.failed {return {}, .Device_Lost}
	commands := b.queue->commandBuffer()
	if commands == nil {return {}, .Device_Failed}
	blit := commands->blitCommandEncoder()
	blit->copyFromTexture(source, 0, 0, {0, 0, 0}, {NS.UInteger(width), NS.UInteger(height), 1}, readback, 0, NS.UInteger(row_bytes), NS.UInteger(row_bytes * height))
	blit->endEncoding()
	commands->commit()
	commands->waitUntilCompleted()
	if commands->status() == .Error {return {}, .Device_Lost}

	pixels, alloc_err := make([dynamic]u8, width * height * 4, allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	bgra := ([^]u8)(readback->contents())[:width * height * 4]
	for i := 0; i < len(bgra); i += 4 {
		pixels[i + 0] = bgra[i + 2]
		pixels[i + 1] = bgra[i + 1]
		pixels[i + 2] = bgra[i + 0]
		pixels[i + 3] = bgra[i + 3]
	}
	return image.Image{width = width, height = height, channels = 4, depth = 8, pixels = pixels}, .None
}

release :: proc(object: ^^$T) {
	if object^ != nil {
		object^->release()
		object^ = nil
	}
}
