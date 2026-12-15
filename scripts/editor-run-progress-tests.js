(async () => {
  // Hover progress popover for working paragraphs and refining changes (run-progress.js).
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const api = window.margins;
  const doc = document.querySelector('#doc');
  const pop = document.querySelector('#runpop');
  const $ = (s) => document.querySelector(s);
  const shown = () => !pop.hidden && pop.style.display === 'flex';
  const hover = (el) => el.dispatchEvent(new MouseEvent('mousemove', {bubbles: true, clientX: 50, clientY: 50}));
  const stops = () => (window.__marginsLog || []).filter((m) => m.type === 'stop');

  assert(pop && !shown(), 'popover starts hidden');
  api.load('<p>Alpha paragraph.</p><p>Beta paragraph.</p><p>Gamma paragraph.</p>');
  const [alpha, beta] = doc.querySelectorAll('#doc > p');

  // 1. Hovering a plain paragraph shows nothing.
  hover(beta);
  assert(!shown(), 'no popover over an idle paragraph');

  // 2. A working paragraph without run details shows a placeholder.
  api.setParagraphWorking(4, alpha.dataset.bid);
  assert(alpha.classList.contains('paragraph-working'), 'paragraph marked working');
  hover(alpha);
  assert(shown(), 'hovering a working paragraph opens the popover');
  assert($('#runprov').textContent === 'Agent' && $('#runact').textContent === 'Starting…', 'placeholder before run details arrive');
  assert(!$('#runstop').hidden, 'stop is available by default');
  assert($('#runinst').hidden, 'empty instruction hidden');

  // 3. Run details render live while open, with step glyphs and details.
  api.setWorkingRuns([
    {step: 4, provider: 'Codex', instruction: 'Tighten this', activity: 'Reading files…', canStop: true, steps: [
      {status: 'done', title: 'Read file', detail: 'notes.md'},
      {status: 'running', title: 'Run command', detail: 'Run command'},
      {status: 'failed', detail: 'only detail'},
      {status: 'denied', title: 'Fetch'},
      {status: 'queued'},
    ]},
    {step: 'bad'},
    null,
  ]);
  assert($('#runprov').textContent === 'Codex' && $('#runinst').textContent === 'Tighten this' && !$('#runinst').hidden,
    'provider and instruction shown');
  assert($('#runact').textContent === 'Reading files…', 'activity shown');
  const rows = [...document.querySelectorAll('#runsteps .runstep')];
  assert(rows.length === 5, 'one row per step');
  assert(rows.map((r) => r.querySelector('.st-mark').textContent).join('') === '✓●✕✕·', 'status glyphs');
  assert(rows[0].querySelector('.st-detail')?.textContent === 'notes.md', 'detail shown when it differs from the title');
  assert(!rows[1].querySelector('.st-detail'), 'detail equal to the title is not repeated');
  assert(rows[2].querySelector('.st-title').textContent === 'only detail', 'detail stands in for a missing title');
  assert(rows[4].querySelector('.st-title').textContent === 'Working…', 'fallback title');
  assert(rows[0].classList.contains('done') && rows[2].classList.contains('failed'), 'rows carry their status class');

  // 4. Waiting for permission and non-stoppable runs.
  api.setWorkingRuns([{step: 4, provider: 'Claude', waiting: true, canStop: false, steps: []}]);
  assert($('#runact').textContent.startsWith('Waiting for your permission'), 'waiting message');
  assert($('#runstop').hidden, 'stop hidden when the run cannot be stopped');
  api.setWorkingRuns([{step: 4, provider: 'Claude', activity: '', steps: []}]);
  assert($('#runact').textContent === 'Thinking…', 'empty activity falls back to Thinking…');

  // 5. Stop posts the hovered step.
  $('#runstop').click();
  assert(stops().at(-1)?.step === 4, 'stop posts the step under the pointer');

  // 6. Leaving schedules a hide that re-entering the popover cancels.
  doc.dispatchEvent(new MouseEvent('mouseleave'));
  pop.dispatchEvent(new MouseEvent('mouseenter'));
  await wait(250);
  assert(shown(), 'entering the popover keeps it open');
  pop.dispatchEvent(new MouseEvent('mouseleave'));
  await wait(250);
  assert(!shown(), 'leaving the popover hides it after a short delay');

  // 7. Finishing the run hides an open popover.
  hover(alpha);
  assert(shown(), 'reopened');
  api.setParagraphWorking(4, null);
  assert(!alpha.classList.contains('paragraph-working') && !shown(), 'clearing the working state hides the popover');
  api.setParagraphWorking(5, alpha.dataset.bid);
  hover(alpha);
  api.setWorkingRuns([]);
  assert(shown() && $('#runprov').textContent === 'Agent', 'an empty run list re-renders the placeholder');
  alpha.remove();
  api.setWorkingRuns([]);
  assert(!shown(), 'a removed paragraph hides the popover');

  // 8. Refining tracked changes use their data-step; read-only documents never show it.
  api.load('<p>Refine me.</p>');
  api.applyEdits(6, [{op: 'replace', blockId: api.getBlocks().blocks[0].id, html: '<p>Refined.</p>'}], false);
  const chg = doc.querySelector('#doc > .chg');
  assert(chg, 'tracked change created');
  api.setWorkingRuns([{step: 6, provider: 'Pi', activity: 'Refining…', steps: []}]);
  hover(chg);
  assert(!shown(), 'a change that is not refining shows nothing');
  chg.classList.add('refining');
  hover(chg);
  assert(shown() && $('#runprov').textContent === 'Pi', 'refining change shows its run');
  chg.dataset.step = 'x';
  pop.hidden = true; pop.style.display = 'none';
  hover(chg);
  assert(!shown(), 'a refining change without a valid step shows nothing');
  chg.dataset.step = '6';
  doc.classList.add('ro');
  hover(chg);
  assert(!shown(), 'read-only documents never show the popover');
  doc.classList.remove('ro');
  hover(chg);
  assert(shown(), 'shown again once editable');
  api.load('<p>Fresh</p>');
  assert(!shown(), 'loading a document resets the popover');

  return 'Editor run progress checks passed';
})();
