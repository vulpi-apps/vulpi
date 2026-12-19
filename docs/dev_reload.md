# Development Page Reload

An app that embeds its front end at build time (`$embed_file` with
`webview.register_protocol_asset`) has no dev server, so every HTML, CSS or JS
edit means a rebuild. `vulpi dev` with a `devUrl` covers apps that run a
bundler's dev server; these helpers cover apps that do not.

```v ignore
import vulpi.webview

opts := webview.DevReloadOptions{
	root: 'ui'          // the folder served as vulpi://app/
	skip: ['tests/']    // prefixes neither served nor watched
}
webview.dev_serve_dir(opts)!
mut watcher := webview.dev_watch_dir(opts, fn [view] () {
	webview.dispatch_main(fn [view] () {
		view.eval('location.reload()') or {}
	}) or {}
})!
// on shutdown
watcher.stop()
```

- `dev_serve_dir` registers every file under `root` as a disk-backed asset on
  the default protocol registry. Assets are read on every request, so an edit
  shows on the next load without registering again.
- `dev_watch_dir` checks the folder every `interval` (250 ms by default),
  hashing each file's path and contents, so an edit that keeps the size or
  lands within the same second still counts. After a change it registers any
  new file, then calls the callback on the watcher's thread. Touch a WebView
  only through `dispatch_main`. The app decides what a change means: a page
  reload, or a message the page handles itself.
- `ProtocolRegistry.serve_dir_from_disk` and `watch_dir_from_disk` do the same
  on a registry of your own.

Both helpers return an error in release builds (`-prod` or
`-d vulpi_release`, see [release_builds.md](release_builds.md)), so a shipped
binary never reads its front end from disk. Gate the calls behind your own
debug define as well, so release builds keep embedding their assets.
