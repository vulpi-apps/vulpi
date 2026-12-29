module webview

#include "@VMODROOT/tray_native.h"

@[typedef]
struct C.VulpiTrayMenuItem {
	id      &char
	label   &char
	kind    i32
	enabled i32
}
