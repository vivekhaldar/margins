'use strict';
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');

module.exports = function loadEditorScript(filename) {
  const context = vm.createContext({});
  const scriptPath = path.join(__dirname, '../Sources/MarginsShared/Resources/Editor', filename);
  vm.runInContext(fs.readFileSync(scriptPath, 'utf8'), context);
  return context;
};
