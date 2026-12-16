// iOS UIActivityViewController FFI for `vulpi.plugins.share`.
module share

$if ios {
	#flag ios -framework UIKit -framework Foundation
	#include "@VMODROOT/share/share_ios.h"

	fn C.vulpi_share_ios_can_share() int
	fn C.vulpi_share_ios_invoke(title &char, text &char, url &char, files &&char, file_count int) int
}
