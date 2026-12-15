(async () => {
  // Inline sync conflict cards (conflicts.js) driven through window.margins, as SyncController does.
  const assert = (value, message) => { if (!value) throw new Error(message); };
  const api = window.margins;
  const doc = document.querySelector('#doc');
  const log = () => window.__marginsLog || [];
  const resolvedMessages = () => log().filter((m) => m.type === 'conflictResolved');
  const cards = () => [...doc.querySelectorAll('.conflict-card')];
  const texts = () => [...doc.children].filter((el) => !el.classList.contains('conflict-card')).map((el) => el.textContent);
  const click = (card, action) => card.querySelector(`button[data-cact="${action}"]`).click();

  const base = '<p>one</p><p>two mine</p><p>three</p><p>four mine</p>';
  const hunks = () => [
    {
      id: 'h1', blockIndex: 1, localBlockCount: 1, localHTML: '<p>two mine</p>', remoteHTML: '<p>two <b>theirs</b></p>',
      wordDiffMetadata: [{kind: 'unchanged', text: 'two '}, {kind: 'removed', text: 'mine'}, {kind: 'added', text: '<theirs>'}],
    },
    {id: 'h2', blockIndex: 3, localBlockCount: 1, localHTML: '<p>four mine</p>', remoteHTML: null, wordDiffMetadata: []},
  ];

  // 1. Cards render over their blocks without entering saved HTML.
  api.load(base);
  api.setConflicts(hunks(), '2026-01-02 09:30', true);
  assert(cards().length === 2, 'one card per hunk');
  const [c1, c2] = cards();
  assert(c1.nextElementSibling.textContent === 'two mine' && c1.nextElementSibling.classList.contains('conflict-hidden'),
    'card sits before its hidden local block');
  assert(c1.nextElementSibling.dataset.conflictId === 'h1', 'hidden block is tagged with the hunk id');
  assert(c1.contentEditable === 'false', 'cards are not editable');
  assert(c1.textContent.includes('Conflict 1 of 2') && c2.textContent.includes('Conflict 2 of 2'), 'cards are numbered');
  assert(c1.textContent.includes('Remote (Drive · 2026-01-02 09:30)'), 'remote label carries the timestamp');
  assert(c1.querySelector('.conflict-pane-body b')?.textContent === 'theirs', 'remote pane shows sanitized remote HTML');
  assert(c1.querySelector('.cd-del')?.textContent === 'mine', 'removed words highlighted');
  assert(c1.querySelector('.cd-add')?.textContent === '<theirs>', 'added words are escaped, not parsed');
  assert(!c2.querySelector('.conflict-diff'), 'no diff section without spans');
  assert(c2.textContent.includes('Deleted on Drive'), 'a remote deletion is labelled');
  assert(c1.querySelector('button[data-cact="agent"]'), 'Merge with Agent offered when allowed');
  assert(c1.classList.contains('conflict-cur') && !c2.classList.contains('conflict-cur'), 'first card is current');
  const saved = api.html();
  assert(!saved.includes('conflict') && !saved.includes('theirs') && saved.includes('two mine'), 'saved HTML has no conflict markup');

  // 2. Navigation wraps around.
  api.navigateConflict(1);
  assert(c2.classList.contains('conflict-cur') && !c1.classList.contains('conflict-cur'), 'next card');
  api.navigateConflict(1);
  assert(c1.classList.contains('conflict-cur'), 'navigation wraps forward');
  api.navigateConflict(-1);
  assert(c2.classList.contains('conflict-cur'), 'navigation wraps backward');

  // 3. Agent merge asks native code and leaves the card.
  click(c1, 'agent');
  const agentMsg = log().filter((m) => m.type === 'mergeConflictWithAgent').at(-1);
  assert(agentMsg && agentMsg.conflictId === 'h1' && agentMsg.hunk.id === 'h1', 'agent merge request posted');
  assert(agentMsg.blockId && agentMsg.blockId === c1.nextElementSibling.dataset.bid, 'agent merge names the target block');
  assert(cards().length === 2, 'agent merge does not resolve the card by itself');

  // 4. Keep Remote replaces the block; Keep Mine on a deletion keeps the local block.
  click(c1, 'remote');
  let msg = resolvedMessages().at(-1);
  assert(msg.conflictId === 'h1' && msg.action === 'remote', 'resolution posted');
  assert(JSON.stringify(msg.remainingIds) === '["h2"]', 'remaining ids reported');
  assert(msg.remainingIndices.h2 === 3, 'remaining hunk index recomputed from the DOM');
  assert(msg.html.includes('two <b>theirs</b>') && !msg.html.includes('two mine'), 'posted HTML has the remote block');
  assert(cards().length === 1 && cards()[0].classList.contains('conflict-cur'), 'remaining card becomes current');
  click(cards()[0], 'mine');
  assert(cards().length === 0 && !doc.querySelector('.conflict-hidden'), 'all cards gone, nothing hidden');
  assert(JSON.stringify(texts()) === JSON.stringify(['one', 'two theirs', 'three', 'four mine']), 'final document');
  assert(resolvedMessages().at(-1).remainingIds.length === 0, 'last resolution reports none remaining');

  // 5. Keep Both keeps local then remote; Keep Remote on a deletion removes the block; Edit reveals and selects.
  api.load(base);
  api.setConflicts(hunks(), null, false);
  assert(!doc.querySelector('button[data-cact="agent"]'), 'no agent button when not allowed');
  assert(cards()[0].textContent.includes('Remote (Drive)') && !cards()[0].textContent.includes('·'), 'plain remote label');
  click(cards()[0], 'both');
  click(cards()[0], 'remote');
  assert(JSON.stringify(texts()) === JSON.stringify(['one', 'two mine', 'two theirs', 'three']), 'both kept, deletion applied');

  api.load(base);
  api.setConflicts(hunks(), null, false);
  // Run the deferred focus synchronously: background windows may never fire animation frames.
  const realRAF = window.requestAnimationFrame;
  window.requestAnimationFrame = (fn) => { fn(0); return 0; };
  try { click(cards()[0], 'edit'); } finally { window.requestAnimationFrame = realRAF; }
  assert(getSelection().toString() === 'two mine', 'Edit selects the local block for editing');
  assert(!doc.querySelector('[data-conflict-id="h1"]'), 'Edit unhides the block');

  // 6. Resolve all, programmatic resolve, unknown ids and clearing.
  api.resolveAllConflicts('remote');
  msg = resolvedMessages().at(-1);
  assert(msg.action === 'all-remote' && msg.remainingIds.length === 0, 'resolve all posts one summary message');
  assert(!texts().includes('four mine'), 'resolve all applied the remote deletion');
  const before = resolvedMessages().length;
  api.resolveAllConflicts('mine');
  assert(resolvedMessages().length === before, 'resolve all with nothing open is silent');
  assert(api.resolveConflict('nope', 'mine') === false, 'unknown conflict id is rejected');

  api.load(base);
  api.setConflicts(hunks(), null, false);
  assert(api.resolveConflict('h2', 'mine') === true, 'programmatic resolve');
  api.setConflicts([], null, false);
  assert(cards().length === 0 && !doc.querySelector('.conflict-hidden'), 'empty list clears cards and unhides blocks');

  // 7. Card placement: shifted blocks, missing local HTML, and inserts with no local side.
  api.load('<p>new first</p><p>one</p><p>two mine</p><p>three</p>');
  api.setConflicts([{id: 's', blockIndex: 1, localBlockCount: 1, localHTML: '<p>two mine</p>', remoteHTML: '<p>x</p>'}], null, false);
  assert(cards()[0].nextElementSibling.textContent === 'two mine', 'card follows its text when the index is stale');
  api.load('<p>a</p><p>b</p>');
  api.setConflicts([{id: 'ins', blockIndex: 1, localBlockCount: 0, localHTML: null, remoteHTML: '<p>remote add</p>'}], null, false);
  assert(cards()[0].textContent.includes('Deleted on this Mac'), 'missing local side labelled');
  assert(cards()[0].nextElementSibling.textContent === 'b' && !doc.querySelector('.conflict-hidden'), 'insert-only card hides nothing');
  click(cards()[0], 'remote');
  assert(JSON.stringify(texts()) === JSON.stringify(['a', 'remote add', 'b']), 'remote insertion placed where the card was');
  api.load('<p>a</p>');
  api.setConflicts([{id: 'far', blockIndex: 99, localBlockCount: 0, localHTML: null, remoteHTML: '<p>tail</p>'}], null, false);
  assert(doc.lastElementChild.classList.contains('conflict-card'), 'an out-of-range index puts the card at the end');
  api.load('<p>multi a</p><p>multi b</p><p>z</p>');
  api.setConflicts([{id: 'm', blockIndex: 0, localBlockCount: 2, localHTML: '<p>multi a</p><p>multi b</p>', remoteHTML: '<p>one</p>'}], null, false);
  assert(doc.querySelectorAll('.conflict-hidden').length === 2, 'multi-block hunks hide every local block');
  click(cards()[0], 'remote');
  assert(JSON.stringify(texts()) === JSON.stringify(['one', 'z']), 'multi-block remote replacement');

  return 'Editor conflicts checks passed';
})();
