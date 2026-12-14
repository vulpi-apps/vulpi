// Run with node --test tools/bridge_invoke.test.mjs
import assert from "node:assert/strict";
import { getEventListeners } from "node:events";
import { readFileSync } from "node:fs";
import test from "node:test";
import { runInNewContext } from "node:vm";

const source = readFileSync(new URL("../webview/webview.v", import.meta.url), "utf8");
const script = source.split("pub const bridge_script_source = '")[1].split("\n'\n")[0];

function setup(reply) {
  const posts = [];
  const timers = new Map();
  function postMessage(raw) {
    posts.push(JSON.parse(raw));
    return reply?.();
  }
  const window = { origin: "vulpi://app", webkit: { messageHandlers: { vulpi: { postMessage } } } };
  window.top = window;
  runInNewContext(script, {
    window,
    setTimeout(fn) { timers.set(0, fn); return 0; },
    clearTimeout(id) { timers.delete(id); },
  });
  const controller = new AbortController();
  const { signal } = controller;
  function assertReleased() {
    assert.equal(timers.size, 0);
    assert.equal(getEventListeners(signal, "abort").length, 0);
    const count = posts.length;
    controller.abort();
    assert.equal(posts.length, count);
  }
  return { bridge: window.__vulpi__, controller, signal, posts, timers, assertReleased };
}

test("completed native replies release a shared signal", async () => {
  const { bridge, signal, assertReleased } = setup(() => Promise.resolve("+pong"));
  for (let i = 0; i < 100; i++) {
    assert.equal(await bridge.invoke("ping", "ping", { signal, timeoutMs: 50 }), "pong");
  }
  assertReleased();
});

test("native rejection releases the timer and listener", async () => {
  const { bridge, signal, assertReleased } = setup(() => Promise.resolve("-denied"));
  await assert.rejects(bridge.invoke("ping", "", { signal, timeoutMs: 50 }), /denied/);
  assertReleased();
});

test("aborting a shared signal cancels only outstanding calls", async () => {
  const { bridge, signal, controller, posts } = setup();
  const first = bridge.invoke("ping", "", { signal });
  const second = bridge.invoke("ping", "", { signal });
  assert.equal(bridge._resolve(posts[0].id, "done"), true);
  assert.equal(await first, "done");
  controller.abort();
  await assert.rejects(second, /cancelled/);
  assert.equal(posts.length, 3);
  assert.equal(posts[2].command, "ipc.cancel");
  assert.equal(posts[2].payload, posts[1].id);
  assert.equal(bridge._resolve(posts[1].id, "late"), false);
});

test("timeout sends one cancellation and ignores late replies", async () => {
  const { bridge, signal, timers, posts, assertReleased } = setup();
  const request = bridge.invoke("ping", "", { signal, timeoutMs: 50 });
  timers.get(0)();
  await assert.rejects(request, /timed out/);
  assert.equal(posts.length, 2);
  assert.equal(posts[1].command, "ipc.cancel");
  assert.equal(bridge._reject(posts[0].id, "late"), false);
  assertReleased();
});

test("synchronous posting failure releases request resources", () => {
  const { bridge, signal, assertReleased } = setup(() => { throw new Error("offline"); });
  assert.throws(() => bridge.invoke("ping", "", { signal, timeoutMs: 50 }), /offline/);
  assertReleased();
});

test("channel events return zero before subscription and after cleanup", () => {
  const { bridge } = setup();
  const received = [];
  const event = "channel:one:data";
  assert.equal(bridge.emit(event, 0), 0);
  const close = bridge.listenChannel("one", { onData: value => received.push(value) });
  assert.equal(bridge.emit(event, 1), 1);
  close();
  close();
  assert.equal(bridge.emit(event, 2), 0);
  assert.deepEqual(received, [1]);
});

test("listener cleanup affects the next emission without changing the current snapshot", () => {
  const { bridge } = setup();
  const received = [];
  bridge.listen("update", () => remove());
  const remove = bridge.listen("update", value => received.push(value));
  assert.equal(bridge.emit("update", 1), 2);
  assert.equal(bridge.emit("update", 2), 1);
  assert.deepEqual(received, [1]);
});
