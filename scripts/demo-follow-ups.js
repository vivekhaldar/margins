(async () => {
  // Walkthrough of the live-app follow-ups: apps always run, every prompt knows the canvas, agents answer
  // in the document. Recorded with real agent turns:
  //   swift build --product margins-cli
  //   swift scripts/demo-live-apps.swift --script scripts/demo-follow-ups.js --agent claude
  // `fixtures` = {latency, archmap, critic}. The harness answers `ask` through margins-cli (same prompts and
  // ReplyPolicy as the app) and reports each turn in window.__demoTurns.
  const api = window.margins, doc = document.querySelector('#doc');
  const bridge = window.webkit.messageHandlers.margins;
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
  const app = name => doc.querySelector(`figure[data-app="${name}"]`);
  const css = document.createElement('style');
  css.textContent = `
    #demo-cap{position:fixed;left:50%;bottom:22px;transform:translateX(-50%);z-index:9999;max-width:900px;padding:12px 18px;border-radius:12px;
      background:rgba(17,17,27,.92);color:#fff;font:15px/1.45 -apple-system,sans-serif;box-shadow:0 8px 30px #0005;text-align:center}
    #demo-cap b{color:#a5b4fc}#demo-cap small{display:block;opacity:.78;font-size:12.5px;margin-top:3px}
    #demo-cap code{font:12.5px ui-monospace,monospace;color:#fde68a}
    #demo-hud{position:fixed;left:16px;top:200px;z-index:9999;max-width:310px;padding:8px 12px;border-radius:10px;background:rgba(17,17,27,.85);color:#fff;
      font:12px/1.5 ui-monospace,monospace;white-space:pre-wrap}
    #demo-cursor{position:fixed;z-index:10000;width:18px;height:18px;margin:-9px 0 0 -9px;border-radius:50%;background:rgba(239,68,68,.55);
      border:2px solid #fff;box-shadow:0 0 0 1px #0004;transition:left .6s ease,top .6s ease;pointer-events:none;left:640px;top:400px}
    #demo-cursor.click{animation:demo-click .35s}@keyframes demo-click{50%{transform:scale(1.8)}}`;
  document.head.appendChild(css);
  const cap = Object.assign(document.createElement('div'), {id: 'demo-cap'});
  const hud = Object.assign(document.createElement('div'), {id: 'demo-hud'});
  const cursor = Object.assign(document.createElement('div'), {id: 'demo-cursor'});
  document.body.append(cap, hud, cursor);
  const say = (html, sub = '') => { cap.innerHTML = html + (sub ? `<small>${sub}</small>` : ''); };
  const turns = () => window.__demoTurns || [];
  function paintHud() {
    const c = window.__demoCounts || {}, last = turns()[turns().length - 1];
    hud.textContent = `latency app runs: ${window.__latencyRuns || 0}\nask msgs:         ${c.ask || 0}\nedited msgs:      ${c.edited || 0}` +
      (last ? `\n\nlast agent turn:\n${last.policy.replace('reply policy: ', 'ReplyPolicy ')}\nedits: ${last.edits} · reply: ${last.reply.length} chars` : '');
  }
  const hudTimer = setInterval(paintHud, 150);
  async function point(el, click = false) {
    const r = el.getBoundingClientRect();
    cursor.style.left = (r.left + Math.min(r.width / 2, 160)) + 'px'; cursor.style.top = (r.top + Math.min(r.height / 2, 14)) + 'px';
    await sleep(700);
    if (click) { cursor.classList.remove('click'); void cursor.offsetWidth; cursor.classList.add('click'); await sleep(200); }
  }
  async function scrollTo(el, block = 'center') { el.scrollIntoView({block, behavior: 'smooth'}); await sleep(900); }
  async function drag(slider, values, ms = 50) {
    const lo = Number(slider.min || 0), hi = Number(slider.max || 100);
    for (const v of values) {
      slider.value = String(v); slider.dispatchEvent(new Event('input', {bubbles: true}));
      const r = slider.getBoundingClientRect();
      cursor.style.transition = 'none';
      cursor.style.left = (r.left + r.width * (v - lo) / (hi - lo || 1)) + 'px'; cursor.style.top = (r.top + r.height / 2) + 'px';
      await sleep(ms);
    }
    cursor.style.transition = '';
  }
  // Use whatever controls an agent-written app has: drag a slider, try a few numbers, press its button.
  async function play(root) {
    const range = root.querySelector('input[type=range]');
    if (range) await drag(range, steps(Number(range.min || 0), Number(range.max || 100), 24).map(Math.round), 120);
    const number = root.querySelector('input[type=number]');
    if (number) {
      await point(number, true);
      const start = Number(number.value) || 100;
      for (const v of [start * 2, start * 5, start / 4, start].map(x => Math.round(x))) {
        number.value = String(v);
        number.dispatchEvent(new Event('input', {bubbles: true})); number.dispatchEvent(new Event('change', {bubbles: true}));
        await sleep(1300);
      }
    }
    const button = root.querySelector('button');
    if (button) { await point(button, true); button.click(); await sleep(1800); }
  }
  const steps = (a, b, n) => Array.from({length: n + 1}, (_, i) => a + (b - a) * i / n);
  // The paragraph holding `text`; earlier agent turns may have rewritten it, so fall back to the first
  // paragraph under "Batching" and its first sentence.
  function locate(text) {
    const ps = [...doc.querySelectorAll('#doc > p')];
    const p = ps.find(el => [...el.childNodes].some(n => n.nodeType === 3 && n.textContent.includes(text)));
    if (p) return {p, text};
    const batching = [...doc.querySelectorAll('#doc > h3')].find(h => h.textContent.includes('Batching'));
    const first = batching?.nextElementSibling?.tagName === 'P' ? batching.nextElementSibling : ps[0];
    const node = [...first.childNodes].find(n => n.nodeType === 3 && n.textContent.trim());
    return {p: first, text: (node.textContent.match(/^[^.]+/) || [node.textContent])[0]};
  }

  // Select `text` inside its paragraph and open a thread the way ⌘J does; type and send `message`.
  async function threadOn(wanted, message) {
    const {p, text} = locate(wanted), node = [...p.childNodes].find(n => n.nodeType === 3 && n.textContent.includes(text));
    const start = node.textContent.indexOf(text), range = document.createRange();
    range.setStart(node, start); range.setEnd(node, start + text.length);
    await scrollTo(p);
    doc.focus(); getSelection().removeAllRanges(); getSelection().addRange(range);
    await sleep(900);
    window.editorAskAboutSelection();
    await sleep(700);
    const input = document.querySelector('#tin');
    for (const ch of message) { input.value += ch; input.dispatchEvent(new Event('input', {bubbles: true})); await sleep(45); }
    await sleep(500);
    input.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true, cancelable: true}));
  }
  // Same as a thread, but replays a recorded first answer (the harness passes it to margins-cli --first-plan).
  function replayThread(wanted, message, firstPlan) {
    const {p, text} = locate(wanted), thread = crypto.randomUUID();
    bridge.postMessage({type: 'ask', thread, message, quote: text, focus: [p.dataset.bid], anchor: p.dataset.bid, firstPlan});
    return thread;
  }
  async function waitTurn(n) {
    while (turns().length < n) await sleep(200);
    await sleep(400);
    return turns()[n - 1];
  }
  async function showChange(step) {
    const chg = doc.querySelector(`.chg[data-step="${step}"]`) || doc.querySelector('.chg');
    if (chg) await scrollTo(chg, 'start');
    return chg;
  }
  async function acceptAll() {
    const ok = doc.querySelector('.chg .tools .ok');
    if (ok) await point(ok, true);
    api.accept({all: true});
    document.querySelector('#tclose')?.click();
    await sleep(1200);
  }

  const prose = '<h1>Serving the ranking model</h1>' +
    '<p>The ranking model runs on a pool of GPU workers behind a single request queue. Each worker pulls requests off the queue and runs them through the model in batches.</p>' +
    '<h3>Batching</h3>' +
    '<p>We batch requests up to 64 at a time and wait at most 8 ms to fill a batch. Larger batches raise throughput but also raise tail latency, so 64 is the largest batch that keeps p99 under our 120 ms budget at peak load.</p>' +
    '<p>At off-peak hours batches rarely fill, so most requests pay the full 8 ms wait for nothing.</p>' +
    '<h3>Rollout</h3>' +
    '<p>We will ship the new batch size behind a flag to 5% of traffic, then ramp over a week while watching p99.</p>';
  api.setOutline(true);
  window.__latencyRuns = 0;

  // 0. Title.
  say('<b>Live apps, follow-ups</b> · apps always run · every prompt knows the canvas · agents answer in the document',
    'Real editor scripts in a WKWebView. Agent turns are real Claude Code calls through margins-cli (same prompts and ReplyPolicy as the app); recording pauses while the model works.');
  api.load(prose + fixtures.latency.trim() + fixtures.critic.trim());
  await sleep(4500);

  // 1. Trust is gone.
  await scrollTo(app('latency'));
  say('<b>1 · Trust is gone.</b> Opening any document runs its apps: no per-document flag, no menu toggle',
    'live-apps.js has no trusted state; AppState+LiveApps.swift and the “Run Live Apps in This Document” toggle are deleted');
  await drag(app('latency').querySelector('input'), [...steps(32, 200, 30), ...steps(200, 48, 30)].map(Math.round), 40);
  await sleep(1500);
  say('History views still stay inert: running them would replay old code and re-fire its <code>ask</code> calls',
    'Same for the deleted side of a tracked change. Not a trust check, just never running the past');
  const saved = api.html();
  api.preview(saved, null);
  await scrollTo(doc.querySelector('figure[data-app="latency"]'));
  await sleep(3200);
  api.endPreview();
  await sleep(600);

  // 2. Doc-first thread: "why?".
  say('<b>2 · Agents answer in the document.</b> ⌘J on a sentence, ask “why?”', 'Before this change, threads often got a long chat answer in the margin card');
  await threadOn('Larger batches raise throughput but also raise tail latency', 'why?');
  let turn = await waitTurn(1);
  await showChange(turn.step);
  say('The answer lands next to the passage as a <b>tracked change</b>; the thread card gets one line',
    `${turn.policy} · reply: “${turn.reply.slice(0, 140)}”`);
  await sleep(6000);
  await acceptAll();

  // 3. Critic panel: an assessment becomes a revision.
  await scrollTo(app('critic'));
  say('The section critic (an app) asks “What\'s the weakest claim in this section?” through the bridge',
    'Assessments become edits: a tracked revision plus a one-line verdict');
  const button = app('critic').querySelector('button');
  await point(button, true);
  button.click();
  turn = await waitTurn(2);
  await showChange(turn.step);
  say('Critique → <b>tracked revision</b> of the weak claim, verdict in one line', `${turn.policy} · reply: “${turn.reply.slice(0, 150)}”`);
  await sleep(6500);
  await acceptAll();

  // 4. Explicit no-edit request stays a reply.
  say('Only an explicit “don\'t edit” gets a reply-only answer');
  await threadOn('wait at most 8 ms to fill a batch', "just tell me, don't edit: is 8 ms a reasonable wait?");
  turn = await waitTurn(3);
  say('Reply only: no edits, a short answer in the margin card', `${turn.policy}`);
  await sleep(6500);
  document.querySelector('#tclose')?.click();

  // 5. The guard: a chatty first answer is moved into the document.
  say('<b>The code guard.</b> Replaying the 886-character chat answer the old prompts gave to “critique this”',
    'ReplyPolicy sees no edits + a long reply, re-asks once with tools off; if that fails it inserts the reply itself');
  replayThread('Larger batches raise throughput', 'critique this', 'chatty-critique');
  turn = await waitTurn(4);
  await showChange(turn.step);
  say('The same content, now a <b>tracked change</b> in the document. One reject undoes it',
    `${turn.policy} · reply: “${turn.reply.slice(0, 140)}”`);
  await sleep(6500);
  const reject = doc.querySelector('.chg .tools .no');
  if (reject) { say('Reject: the document is back as it was'); await point(reject, true); api.reject({all: true}); await sleep(2500); }

  // 6. Canvas-aware: the agent may answer with an app.
  say('<b>3 · Every prompt knows the canvas.</b> Prose, table, diagram, or a running app: the agent picks the form',
    'Nobody asked for an app here; the canvas section says to use one when the reader should be able to change something');
  await threadOn('At off-peak hours batches rarely fill', 'help me pick the right wait for our traffic');
  turn = await waitTurn(5);
  await showChange(turn.step);
  const newApp = doc.querySelector(`.chg[data-step="${turn.step}"] ins figure[data-app]`);
  if (newApp) {
    say(`The agent answered with a <b>live app</b> (<code>${newApp.dataset.app}</code>) plus a sentence of prose`, `${turn.policy}`);
    await sleep(2500);
    document.querySelector('#tclose')?.click();
    await scrollTo(newApp);
    await play(newApp);
    await sleep(2500);
  } else {
    const added = sel => doc.querySelector(`.chg[data-step="${turn.step}"] ins ${sel}`);
    const form = added('table') ? 'a table' : added('svg') ? 'a diagram' : 'prose';
    say(`This time the agent chose ${form}: an app is an option, not a requirement`, `${turn.policy}`);
    await sleep(6000);
  }
  await acceptAll();

  // 7. Semantic zoom sees apps as interactive captions.
  say('<b>Semantic zoom</b> (50%, real summary): each app comes through as its caption marked “(interactive)”',
    'SemanticZoom.liveHTML swaps app source for a stand-in that keeps the block id');
  bridge.postMessage({type: 'demoZoom', html: api.snapshot().html, stop: 50});
  while (!window.__demoZoomed) await sleep(200);
  await sleep(800);
  const standIn = [...doc.querySelectorAll('figcaption')].find(f => f.textContent.includes('(interactive)'));
  if (standIn) {
    await scrollTo(standIn);
    say('Click an “(interactive)” caption to jump to the running app');
    await sleep(2200);
    await point(standIn, true);
    standIn.dispatchEvent(new MouseEvent('click', {bubbles: true, cancelable: true}));
    await sleep(2500);
    say('Back at 100%, on the running app');
  } else {
    say('The summary kept no app stand-in this time');
    await sleep(3000);
    api.clearSemanticZoom();
  }
  await sleep(3500);

  say('<b>Follow-ups</b> · no trust flag · canvas section in every prompt · reply capped at two sentences · ReplyPolicy guard',
    'Tests: swift run MarginsSelfTest · swift scripts/test-editor-apps.swift · scripts/eval-doc-first.sh (⌘J set: 2/5 → 4/5 edits on Claude and Codex)');
  await sleep(5000);
  clearInterval(hudTimer);
  return JSON.stringify(turns());
})();
