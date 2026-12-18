(async () => {
  // Scripted walkthrough of live apps, recorded by scripts/demo-live-apps.swift.
  // Every step drives the real editor (window.margins.*) exactly as the Swift app does.
  // `fixtures` = {latency, archmap, critic}; native counts arrive in window.__demoCounts.
  const api = window.margins, doc = document.querySelector('#doc'), scroller = document.querySelector('#scroll');
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
  const app = name => doc.querySelector(`figure[data-app="${name}"]`);
  const css = document.createElement('style');
  css.textContent = `
    #demo-cap{position:fixed;left:50%;bottom:22px;transform:translateX(-50%);z-index:9999;max-width:880px;padding:12px 18px;border-radius:12px;
      background:rgba(17,17,27,.92);color:#fff;font:15px/1.45 -apple-system,sans-serif;box-shadow:0 8px 30px #0005;text-align:center}
    #demo-cap b{color:#a5b4fc}#demo-cap small{display:block;opacity:.75;font-size:12.5px;margin-top:3px}
    #demo-hud{position:fixed;right:16px;top:96px;z-index:9999;padding:8px 12px;border-radius:10px;background:rgba(17,17,27,.85);color:#fff;
      font:12px/1.5 ui-monospace,monospace;white-space:pre}
    #demo-cursor{position:fixed;z-index:10000;width:18px;height:18px;margin:-9px 0 0 -9px;border-radius:50%;background:rgba(239,68,68,.55);
      border:2px solid #fff;box-shadow:0 0 0 1px #0004;transition:left .6s ease,top .6s ease;pointer-events:none;left:640px;top:400px}
    #demo-cursor.click{animation:demo-click .35s}@keyframes demo-click{50%{transform:scale(1.8)}}`;
  document.head.appendChild(css);
  const cap = Object.assign(document.createElement('div'), {id: 'demo-cap'});
  const hud = Object.assign(document.createElement('div'), {id: 'demo-hud'});
  const cursor = Object.assign(document.createElement('div'), {id: 'demo-cursor'});
  document.body.append(cap, hud, cursor);
  const say = (html, sub = '') => { cap.innerHTML = html + (sub ? `<small>${sub}</small>` : ''); };
  let saved = '';
  const counts = () => window.__demoCounts || {};
  function paintHud() {
    // flash() can leave an empty class attribute on freshly inserted blocks; that is not app state.
    const c = counts(), same = api.html().replace(/ class=""/g, '') === saved.replace(/ class=""/g, '');
    hud.textContent = `trusted:        ${window.MarginsLiveApps.isTrusted()}\nedited msgs:    ${c.edited || 0}\nreviewed msgs:  ${c.reviewed || 0}\n` +
      `ask msgs:       ${c.ask || 0}\nlatency runs:   ${window.__latencyRuns || 0}\nsaved == source ${same ? '✓' : '✗ (changed)'}`;
  }
  const hudTimer = setInterval(paintHud, 120);
  async function point(el, click = false) {
    const r = el.getBoundingClientRect();
    cursor.style.left = (r.left + r.width / 2) + 'px'; cursor.style.top = (r.top + r.height / 2) + 'px';
    await sleep(700);
    if (click) { cursor.classList.remove('click'); void cursor.offsetWidth; cursor.classList.add('click'); await sleep(200); }
  }
  async function scrollTo(el, block = 'center') { el.scrollIntoView({block, behavior: 'smooth'}); await sleep(900); }
  async function drag(slider, values, ms = 60) {
    for (const v of values) {
      slider.value = String(v); slider.dispatchEvent(new Event('input', {bubbles: true}));
      const r = slider.getBoundingClientRect();
      cursor.style.transition = 'none';
      cursor.style.left = (r.left + r.width * (v - 1) / 255) + 'px'; cursor.style.top = (r.top + r.height / 2) + 'px';
      await sleep(ms);
    }
    cursor.style.transition = '';
  }
  const range = (a, b, step) => { const out = []; for (let v = a; step > 0 ? v <= b : v >= b; v += step) out.push(v); return out; };

  const prose = '<h1>Interactive mini-apps inside the doc</h1>' +
    '<p>The canvas is already a web view: one <code>WKWebView</code> owned by <code>EditorBridge</code>, loading <code>editor.html</code> and the plain editor scripts.</p>' +
    '<h3>Decision: Option A</h3><p>We go with the live page. Widgets that can call <code>ask</code> and <code>refine</code> directly are a feature.</p>' +
    '<p>Source is canonical: <code>blocksFrom</code> and <code>keepAttr</code> keep app internals verbatim in trusted docs, and saves write the source, never the live DOM.</p>' +
    '<p>The <code>margins</code> and <code>assets</code> handlers stay open to doc script, and <code>AppState</code> routes what apps post.</p>' +
    '<h3>Test apps</h3><p>Three in-page apps exercise the design end to end.</p>';
  api.setOutline(true);

  // 1. An opened (untrusted) file: apps stay inert.
  api.setLiveAppsTrusted(false);
  api.load(prose + fixtures.latency.trim());
  saved = api.html();
  say('<b>Live apps in Margins</b> · Option A: the document itself runs HTML, CSS and JS', 'Recorded in a WKWebView harness running the real editor scripts (scripts/demo-live-apps.swift)');
  await sleep(3200);
  await scrollTo(app('latency'));
  say('A received or opened file is <b>untrusted</b>: its app is shown as inert source, nothing runs');
  await sleep(3500);

  // 2. Trust the document.
  say('Agent ▸ <b>Run Live Apps in This Document</b>: the same block becomes a running app', 'Docs created in Margins start trusted; trust is stored per document on this Mac, never in the file');
  api.setLiveAppsTrusted(true);
  await sleep(1200); await scrollTo(app('latency'));
  await sleep(2200);

  // 3. Drag the slider: not an edit.
  say('Dragging the slider redraws the <code>&lt;canvas&gt;</code>, but it is <b>not an author edit</b>', 'No dirty/edited messages, no version, and the saved HTML stays byte-identical to the source');
  const slider = app('latency').querySelector('input');
  await point(slider);
  await drag(slider, [...range(32, 256, 4), ...range(256, 1, -5), ...range(1, 48, 2)], 45);
  await sleep(1500);

  // 4. Agent proposes a change to the app.
  say('Ask the agent: “add network overhead to the model” → a <b>tracked change</b>', 'The old version is shown as inert source; only the proposed side runs');
  const block = api.getBlocks().blocks.find(b => b.html.includes('data-app="latency"'));
  api.applyEdits(2, [{op: 'replace', blockId: block.id, html: block.html.replace('NETWORK_MS = 0', 'NETWORK_MS = 12')}], false);
  saved = api.html();
  await sleep(600);
  const chg = doc.querySelector('.chg');
  await scrollTo(chg.querySelector('ins'), 'start');
  await sleep(1800);
  await drag(chg.querySelector('ins input'), range(48, 160, 4), 50);
  await sleep(1200);
  say('Accept keeps the running proposal: no second instance, no re-run');
  await scrollTo(chg, 'start');
  const ok = chg.querySelector('.tools .ok');
  await point(ok, true);
  api.accept({cid: chg.dataset.cid});
  saved = api.html();
  await sleep(2500);

  // 5. Clickable architecture map: inline SVG with on* handlers.
  say('Inline <code>&lt;svg&gt;</code> with <code>onclick</code> handlers now survives the sanitizer and save', 'Hover shows a tooltip; click scrolls to the first paragraph naming that component');
  const anchor = doc.querySelectorAll('#doc > p')[0];
  api.applyEdits(3, [{op: 'insertAfter', blockId: anchor.dataset.bid, html: fixtures.archmap.trim()}], true);
  saved = api.html();
  await scrollTo(app('archmap'));
  await sleep(1200);
  for (const index of [2, 4]) {
    const node = app('archmap').querySelectorAll('.node')[index];
    await point(node);
    window.archmapTip(node, {});
    await sleep(1500);
    window.archmapTip(null);
    await point(node, true);
    node.dispatchEvent(new MouseEvent('click', {bubbles: true}));
    await sleep(2200);
    await scrollTo(app('archmap'));
  }
  say('The highlight uses the CSS Highlight API, so it never reaches the file', 'saved == source stays ✓');
  await sleep(2500);

  // 6. Section critic: drives the agent through the open bridge.
  const tests = [...doc.querySelectorAll('#doc > h3')].pop();
  api.applyEdits(4, [{op: 'insertAfter', blockId: tests.nextElementSibling.dataset.bid, html: fixtures.critic.trim()}], true);
  saved = api.html();
  await scrollTo(app('critic'));
  say('The <b>section critic</b> lists every h3 and posts <code>ask</code> straight to <code>webkit.messageHandlers.margins</code>');
  await sleep(2600);
  say('Edit a heading: the panel\'s own MutationObserver keeps the list current, with no feedback loop');
  api.applyEdits(5, [{op: 'insertAfter', blockId: doc.lastElementChild.dataset.bid, html: '<h3>Rollout</h3><p>Ship behind the trust flag first.</p>'}], true);
  saved = api.html();
  await sleep(2600);
  const button = app('critic').querySelector('button');
  say('Click “Ask the critic”: a thread opens on that section', 'Native side stubbed in this harness: it echoes the thread back the way AppState does (no model call)');
  await point(button, true);
  button.click();
  await sleep(4500);
  api.endPreview();
  document.querySelector('#tclose')?.click();

  // 7. History and trust off.
  say('History views stay inert: old versions never run', 'api.preview(version) renders apps as source');
  api.preview(saved, null);
  await scrollTo(doc.querySelector('figure[data-app="latency"]'));
  await sleep(3000);
  api.endPreview();
  await sleep(500);
  say('Turning trust off pauses every app in place; turning it on resumes them', 'Saved HTML is the same either way');
  api.setLiveAppsTrusted(false);
  await scrollTo(app('archmap'));
  await sleep(2500);
  api.setLiveAppsTrusted(true);
  await sleep(2500);
  say('<b>Live apps</b> · source-canonical saves · run-once scripts · isolated events · per-document trust', 'Branch feat/live-doc-apps · tests: swift scripts/test-editor-apps.swift');
  await sleep(3500);
  clearInterval(hudTimer);
  return 'done';
})();
