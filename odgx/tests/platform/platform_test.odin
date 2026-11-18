// Run from trellis/:  odin run tools/task -collection:trellis=. -- test platform
//
// Tests of the platform package as a host drives it. Each test opens one small
// window that is never shown or activated, and sends input only to that window,
// by the OS's own messages (SendMessageW on Windows). The tests live in one
// file per OS; this file keeps the package whole on an OS that has none yet.
package platform_test
