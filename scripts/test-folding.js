#!/usr/bin/env node
// Unit checks for section folding's pure layout and hierarchy helpers.
'use strict';
const assert = require('node:assert/strict');
const loadEditorScript = require('./load-editor-script');

const {computeFoldState, headingLevel} = loadEditorScript('folding.js').MarginsFolding;

const blocks = [
  {id: 'b1', level: 1}, // H1
  {id: 'b2', level: 0}, // p
  {id: 'b3', level: 2}, // H2
  {id: 'b4', level: 0}, // p
  {id: 'b5', level: 3}, // H3
  {id: 'b6', level: 0}, // p
  {id: 'b7', level: 2}, // H2 (empty)
  {id: 'b8', level: 1}, // H1 (empty)
];

// Unfolded baseline
const open = computeFoldState(blocks, new Set());
assert.equal(open[0].childCount, 6);
assert.equal(open[0].foldable, true);
assert.equal(open[2].childCount, 3);
assert.equal(open[4].childCount, 1);
assert.equal(open[6].foldable, false, 'empty H2 is not foldable');
assert.equal(open[7].foldable, false, 'trailing empty H1 is not foldable');
assert.ok(open.every((x) => !x.hidden && !x.folded));

// Fold H2 (b3): hides b4, b5, b6; stops at b7 (next H2)
const foldH2 = computeFoldState(blocks, new Set(['b3']));
assert.deepEqual(
  foldH2.map((x) => x.hidden),
  [false, false, false, true, true, true, false, false]
);
assert.equal(foldH2[2].folded, true);

// Fold both H1 (b1) and inner H2 (b3): hides b2..b7, stops at b8
const foldBoth = computeFoldState(blocks, new Set(['b1', 'b3']));
assert.deepEqual(
  foldBoth.map((x) => x.hidden),
  [false, true, true, true, true, true, true, false]
);
assert.equal(foldBoth[0].folded, true);
assert.equal(foldBoth[2].folded, true, 'inner H2 remembers folded state while hidden');

// Folding an empty heading is a no-op
const foldEmpty = computeFoldState(blocks, new Set(['b7']));
assert.equal(foldEmpty[6].folded, false);
assert.ok(foldEmpty.every((x) => !x.hidden));

// headingLevel checks
assert.equal(headingLevel({nodeType: 1, tagName: 'H1', classList: {contains: () => false}}), 1);
assert.equal(headingLevel({nodeType: 1, tagName: 'H3', classList: {contains: () => false}}), 3);
assert.equal(headingLevel({nodeType: 1, tagName: 'P', classList: {contains: () => false}}), 0);
assert.equal(headingLevel({
  nodeType: 1,
  tagName: 'DIV',
  classList: {contains: (c) => c === 'chg'},
  querySelector: () => ({
    firstElementChild: {tagName: 'H2'},
    children: [{tagName: 'H2'}],
  }),
}), 2);

console.log('folding checks passed');
