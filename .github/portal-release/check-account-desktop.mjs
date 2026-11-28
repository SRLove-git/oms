const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const debug = "http://127.0.0.1:" + (process.env.CHROME_DEBUG_PORT || "9222");
const url = process.argv[2];
const target = await fetch(debug + "/json/new?" + encodeURIComponent(url), { method: "PUT" }).then((r) => r.json());
const connection = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve, reject) => {
  connection.addEventListener("open", resolve, { once: true });
  connection.addEventListener("error", reject, { once: true });
});
let counter = 0;
function evalInPage(expression) {
  return new Promise((resolve, reject) => {
    const id = ++counter;
    function onMessage(event) {
      const response = JSON.parse(event.data);
      if (response.id !== id) return;
      connection.removeEventListener("message", onMessage);
      if (response.error || response.result.exceptionDetails) reject(new Error("Browser could not inspect section 04"));
      else resolve(response.result.result.value);
    }
    connection.addEventListener("message", onMessage);
    connection.send(JSON.stringify({ id, method: "Runtime.evaluate", params: { expression, returnByValue: true } }));
  });
}
try {
  let info;
  for (let n = 0; n < 140; n++) {
    info = await evalInPage(`(() => {
      const label = document.querySelector('#portal-act-04 h2.portal-eyebrow');
      if (!label || document.documentElement.dataset.portalFlip !== 'true') return null;
      return {size: parseFloat(getComputedStyle(label).fontSize), title:label.textContent.trim(), width:innerWidth, links:document.querySelectorAll('#portal-act-04 a').length};
    })()`);
    if (info) break;
    await pause(220);
  }
  if (!info || info.width < 1024 || info.size > 16 || info.title !== "04 / ACCOUNT & SUPPORT" || info.links !== 6) {
    throw new Error("Invalid desktop account label or destinations " + JSON.stringify(info));
  }
  console.log(new URL(url).pathname, "desktop section 04 verified", info.size + "px", info.links, "links");
} finally {
  connection.close();
  await fetch(debug + "/json/close/" + target.id);
}
