const pause = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const debug = "http://127.0.0.1:" + (process.env.CHROME_DEBUG_PORT || "9222");
const url = process.argv[2];
const target = await fetch(debug + "/json/new?about:blank", { method: "PUT" }).then((r) => r.json());
const connection = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((resolve,reject) => {
  connection.addEventListener("open",resolve,{once:true});
  connection.addEventListener("error",reject,{once:true});
});
let id = 0;
function send(method, params = {}) {
  return new Promise((resolve,reject) => {
    const current = ++id;
    function onMessage(event) {
      const reply = JSON.parse(event.data);
      if (reply.id !== current) return;
      connection.removeEventListener("message", onMessage);
      if (reply.error || reply.result?.exceptionDetails) reject(new Error("Chrome failed at " + method));
      else resolve(reply.result);
    }
    connection.addEventListener("message",onMessage);
    connection.send(JSON.stringify({id:current,method,params}));
  });
}
try {
  await send("Emulation.setDeviceMetricsOverride",{width:1440,height:900,screenWidth:1440,screenHeight:900,deviceScaleFactor:1,mobile:false});
  await send("Emulation.setTouchEmulationEnabled",{enabled:false});
  await send("Page.bringToFront");
  const navigation = await send("Page.navigate",{url});
  if (navigation.errorText) throw new Error(navigation.errorText);
  let info;
  for (let n=0;n<140;n++) {
    const result=await send("Runtime.evaluate",{returnByValue:true,expression:`(() => {
      const label=document.querySelector('#portal-act-04 h2.portal-eyebrow'), stage=document.querySelector('.portal-motion');
      if (!stage || !label || document.readyState !== 'complete') return {url:location.href,ready:document.readyState,labelFound:!!label,jsReady:!!document.querySelector('.portal-motion-ready'), w:innerWidth,h:innerHeight};
      const previous=stage.getAttribute('data-portal-flip');
      const naturalSize=parseFloat(getComputedStyle(label).fontSize);
      // Some headless runners report a coarse or absent pointer. Exercise the
      // same CSS selector that applies to the live desktop stage in that case.
      stage.setAttribute('data-portal-flip','true');
      const desktopSize=parseFloat(getComputedStyle(label).fontSize);
      if (previous===null) stage.removeAttribute('data-portal-flip');
      else stage.setAttribute('data-portal-flip',previous);
      return {url:location.href,ready:document.readyState,done:true,width:innerWidth,height:innerHeight,naturalSize,desktopSize,flip:previous,readyJS:stage.classList.contains('portal-motion-ready'),title:label.textContent.trim(),links:document.querySelectorAll('#portal-act-04 a').length};
    })()`});
    info=result.result.value;
    if (info.done) break;
    await pause(220);
  }
  console.log("Desktop account check",JSON.stringify(info));
  if (!info.done || info.width !==1440 || info.height!==900 || info.naturalSize>16 || info.desktopSize>16 || info.title!=="04 / ACCOUNT & SUPPORT" || info.links!==6) throw new Error("Rendered section 04 label or destinations do not match.");
} finally {
  connection.close();
  await fetch(debug + "/json/close/" + target.id);
}
