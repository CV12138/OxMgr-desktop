(() => {
  const replies = new EventTarget();
  Object.defineProperty(window, "oxDesktop", {
    value: Object.freeze({
      supportsUpdates: false,
      postMessage: request => window.ipc.postMessage(JSON.stringify(request)),
      addEventListener: (name, listener) => replies.addEventListener(name, listener),
      reply: data => replies.dispatchEvent(new MessageEvent("message", { data })),
    }),
  });
})();
