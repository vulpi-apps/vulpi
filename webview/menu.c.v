module webview

#include "@VMODROOT/menu_native.h"

@[typedef]
struct C.VulpiMenuEntry {
	parent              i32
	kind                i32
	enabled             i32
	label               &char
	script              &char
	id                  &char
	accelerator         &char
	role                i32
	checked             i32
	is_check            i32
	visible             i32
	icon_path           &char
	about_app_name      &char
	about_version       &char
	about_copyright     &char
	about_website       &char
	about_icon_path     &char
	about_website_label &char
	about_icon_rgba     &u8
	about_icon_width    i32
	about_icon_height   i32
	about_icon_png      &u8
	about_icon_png_len  i32
	emit_event_only     i32
	accelerator_mode    i32
}
