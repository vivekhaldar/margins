(async () => {
  // Live apps (live-apps.js): trust, source-canonical saves, run-once, isolation, tracked changes.
  // `fixtures` is passed in by editor-test-runner.swift: {latency, archmap, critic} app sources.
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const api = window.margins;
  const doc = document.querySelector('#doc');
  const tick = (ms = 30) => new Promise(resolve => setTimeout(resolve, ms));
  const log = () => window.__marginsLog || [];
  const posted = type => log().filter(m => m.type === type);
  const app = name => doc.querySelector(`figure[data-app="${name}"]`);
  const blockOf = name => api.getBlocks().blocks.find(b => b.html.includes(`data-app="${name}"`));
  const prose = '<h1>Live page</h1><h3>Bridge</h3><p>EditorBridge owns the web view and loads editor.html.</p>' +
    '<h3>Sanitizer</h3><p>blocksFrom and keepAttr sanitize agent edits.</p><p>AppState routes agent work.</p>';
  const source = prose + fixtures.latency.trim() + fixtures.critic.trim();

  // ---------- untrusted: inert, source preserved ----------
  window.__latencyRuns = 0; window.__criticRenders = 0;
  api.setLiveAppsTrusted(false);
  api.load(source);
  const saved = api.html();
  assert(app('latency').querySelector('.app-inert pre'), 'untrusted app renders as inert source');
  assert(!app('latency').querySelector('canvas') && window.__latencyRuns === 0, 'untrusted app never runs');
  assert(saved.includes('<script>') && saved.includes('NETWORK_MS'), 'untrusted save keeps the app source');
  assert(!saved.includes('data-app-src') && !saved.includes('app-inert'), 'parking and inert chrome never reach the file');
  api.load(saved);
  assert(api.html() === saved, 'untrusted save round-trips byte-identically');

  // ---------- trusted: runs once ----------
  api.setLiveAppsTrusted(true);
  assert(window.__latencyRuns === 1, 'trusting the document runs the app once: ' + window.__latencyRuns);
  assert(app('latency').querySelector('canvas') && app('latency').contentEditable === 'false', 'live app is a non-editable island');
  assert(/p50 .* ms/.test(app('latency').querySelector('.lat-stats').textContent), 'app rendered its stats');
  assert(api.html() === saved, 'running the app does not change saved HTML');
  assert(getComputedStyle(doc.querySelector('#doc > p')).color !== getComputedStyle(app('latency').querySelector('p')).color,
    'scoped app CSS leaves prose alone');

  // ---------- 50 slider drags are not edits ----------
  const before = log().length;
  const slider = app('latency').querySelector('input');
  for (let i = 0; i < 50; i++) {
    slider.value = String(1 + (i * 5) % 256);
    slider.dispatchEvent(new Event('input', {bubbles: true}));
    slider.dispatchEvent(new KeyboardEvent('keydown', {key: 'j', bubbles: true}));
  }
  api.flushForSave();
  await tick(60);
  const after = log().slice(before);
  assert(!after.some(m => ['dirty', 'edited', 'reviewed'].includes(m.type)), 'slider drags post no dirty/edited: ' + JSON.stringify(after.map(m => m.type)));
  assert(!doc.querySelector('.chg.cur'), 'app key presses never reach review shortcuts');
  assert(api.html() === saved, 'saved file stays byte-identical after drags');
  assert(app('latency').querySelector('.lat-stats').textContent.includes('batch ' + slider.value), 'app redrew on drag');

  // ---------- zen, semantic zoom and history keep one instance ----------
  api.setZenMode({enabled: true}); api.setZenMode({enabled: false});
  api.setSemanticZoomLoading(50);
  assert(app('latency').querySelector('.app-inert'), 'semantic zoom preview shows apps inert');
  api.setSemanticZoom('<h1>Live page</h1><p>Summary.</p>', 50);
  api.clearSemanticZoom();
  api.preview(saved, null);
  assert(app('latency').querySelector('.app-inert') && window.__latencyRuns === 1, 'history view is inert and runs nothing');
  api.endPreview();
  assert(window.__latencyRuns === 1 && app('latency').querySelector('canvas'), 'round trips keep exactly one running instance');
  assert(api.html() === saved, 'round trips leave saved HTML unchanged');

  // ---------- tracked change: only <ins> runs; accept and reject both work ----------
  const latency = blockOf('latency');
  assert(latency && latency.html.includes('NETWORK_MS = 0') && !latency.html.includes('app-inert'), 'agent sees app source, not DOM');
  const edited = latency.html.replace('NETWORK_MS = 0', 'NETWORK_MS = 2.5');
  api.applyEdits(2, [{op: 'replace', blockId: latency.id, html: edited}], false);
  const chg = doc.querySelector('.chg');
  assert(chg.querySelector('del figure[data-app] .app-inert pre'), 'deleted side shows the old source as inert text');
  assert(chg.querySelector('ins figure[data-app] canvas') && window.__latencyRuns === 2, 'only the proposed side runs');
  assert(api.getBlocks().blocks.find(b => b.pending).html.includes('NETWORK_MS = 2.5'), 'pending block diff is source');
  api.reject({all: true});
  assert(window.__latencyRuns === 3 && app('latency').querySelector('canvas'), 'reject restores a working app');
  assert(api.html() === saved, 'reject restores the original source');
  api.applyEdits(3, [{op: 'replace', blockId: blockOf('latency').id, html: edited}], false);
  api.accept({all: true});
  assert(window.__latencyRuns === 4, 'accept keeps the running proposal instead of re-running it');
  assert(api.html().includes('NETWORK_MS = 2.5') && !api.html().includes('<del'), 'accept saves the new source');

  // ---------- architecture map: SVG and on* survive, highlight never saves ----------
  api.applyEdits(4, [{op: 'insertAfter', blockId: doc.querySelector('#doc > p').dataset.bid, html: fixtures.archmap.trim()}], true);
  const map = app('archmap');
  assert(map && map.querySelector('svg .node[onclick]') && window.__archmapRuns === 1, 'trusted agent edit keeps inline SVG and handlers');
  const withMap = api.html();
  assert(withMap.includes('onclick="archmapGo(this)"') && withMap.includes('<svg'), 'handlers survive save');
  api.load(withMap);
  assert(window.__archmapRuns === 2 && api.html() === withMap, 'map survives reload');
  app('archmap').querySelector('.node').dispatchEvent(new MouseEvent('click', {bubbles: true}));
  assert(window.__archmapLast === 'EditorBridge' && api.html() === withMap, 'click jumps to prose; highlight never reaches the file');
  api.showFind();
  const findin = document.querySelector('#findin');
  findin.value = 'margins/assets'; findin.dispatchEvent(new Event('input'));
  assert(document.querySelector('#findcount').textContent === 'No matches', 'find ignores text inside apps');
  findin.value = 'EditorBridge'; findin.dispatchEvent(new Event('input'));
  assert(document.querySelector('#findcount').textContent === '1 of 1', 'find still searches prose');
  document.querySelector('#findclose').click();

  // ---------- copy/paste an app; foreign app markup is stripped ----------
  const range = document.createRange();
  range.setStartBefore(app('archmap')); range.setEndAfter(app('archmap'));
  doc.focus(); getSelection().removeAllRanges(); getSelection().addRange(range);
  const dt = new DataTransfer();
  const copy = new ClipboardEvent('copy', {clipboardData: dt, bubbles: true, cancelable: true});
  doc.dispatchEvent(copy);
  const copied = dt.getData('application/x-margins-app+html');
  assert(copy.defaultPrevented && copied.includes('onclick="archmapGo(this)"') && !copied.includes('data-app-src'), 'copy carries app source');
  getSelection().collapse(doc.querySelector('#doc > h1').firstChild, 1);
  const paste = new DataTransfer(); paste.setData('application/x-margins-app+html', copied); paste.setData('text/html', copied);
  doc.dispatchEvent(new ClipboardEvent('paste', {clipboardData: paste, bubbles: true, cancelable: true}));
  assert(doc.querySelectorAll('figure[data-app="archmap"]').length === 2 && window.__archmapRuns === 3, 'paste gives a second working map');
  const foreign = new DataTransfer();
  foreign.setData('text/html', '<figure data-app="x"><p>web</p><script>window.__pwned = 1</script></figure>');
  doc.dispatchEvent(new ClipboardEvent('paste', {clipboardData: foreign, bubbles: true, cancelable: true}));
  await tick();
  assert(!app('x') && !window.__pwned, 'web paste never becomes a live app');

  // ---------- section critic drives the agent directly ----------
  const critic = app('critic');
  const labels = () => [...critic.querySelectorAll('li span')].map(s => s.textContent);
  assert(labels().join('|') === 'Bridge|Sanitizer', 'critic lists every h3: ' + labels());
  critic.querySelector('button').click();
  const ask = posted('ask').pop();
  assert(ask && /^[0-9a-f-]{36}$/.test(ask.thread) && ask.message === "What's the weakest claim in this section?", 'click posts ask');
  const bridge = doc.querySelector('#doc > h3');
  const sectionIds = [bridge, bridge.nextElementSibling, bridge.nextElementSibling.nextElementSibling].map(el => el.dataset.bid);
  assert(JSON.stringify(ask.focus) === JSON.stringify(sectionIds) && ask.quote === 'Bridge', 'ask focuses the section blocks: ' + JSON.stringify(ask));
  const h3 = [...doc.querySelectorAll('#doc > h3')].pop();
  api.applyEdits(5, [{op: 'insertAfter', blockId: h3.dataset.bid, html: '<h3>Rollout</h3><p>Ship it.</p>'}], true);
  await tick();
  assert(labels().join('|') === 'Bridge|Sanitizer|Rollout', 'heading edits update the list');
  const renders = window.__criticRenders;
  await tick(100);
  assert(window.__criticRenders === renders, 'no feedback loop with the editor observers');

  // ---------- trust off: everything inert, agent scripts stripped ----------
  api.setLiveAppsTrusted(false);
  assert(!critic.querySelector('button') && critic.querySelector('.app-inert'), 'untrusted critic is inert');
  api.applyEdits(6, [{op: 'insertAfter', blockId: h3.dataset.bid, html: '<figure data-app="evil"><script>window.__evil = 1</script><p>x</p></figure>'}], true);
  assert(!window.__evil && !api.html().includes('__evil'), 'untrusted agent edits are sanitized');
  return 'Editor live apps checks passed';
})();
