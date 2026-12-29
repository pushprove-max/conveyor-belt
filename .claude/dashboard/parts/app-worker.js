// SPDX-License-Identifier: Apache-2.0
// The Board and Pulse read the same session actions (watch in session.sh).
(() => {
  'use strict';
  const card = /c\d{8}T\d{6}-[\w.-]+/g;
  const file = path => path.trim().replace(/['"]+$/, '').split('/').pop().replace(card, '');
  const named = (verb, path) => [verb, file(path)].filter(Boolean).join(' ');
  const status = text => text.replace(card, 'another card').replace(/(?<=^|[\s("'[])(?:~|\$HOME)?\/\S+/g, file);
  function search(pattern) {
    const words = pattern.replace(card, '').replace(/(?:~|\/|\$HOME\/)\S*/g, ' ')
      .replace(/\[([a-z])\1\]/gi, '$1').replace(/\[[^\]]*\]|\\[a-z]|\{\d+,?\d*\}/gi, ' ')
      .match(/[\p{L}\p{N}_-]+/gu);
    return 'Searching the code' + (words ? ' for "' + words.join(' ') + '"' : '');
  }
  function command(input) {
    const cmd = input.trim().replace(/^(?:\/[\w./-]+\/)?(?:ba|z)?sh\s+-\w*c\s+['"]?/, '')
      .replace(/^__cv_out\s*\(\)\s*\{\s*/, '')
      .replace(/^cd\s+[^;&]+[;&]+\s*/, '').replace(/^(?:\w+=\S+ |timeout \d+\w* |env |sudo )+/, '');
    // Stop at the first unquoted shell operator, including a redirect's file descriptor.
    const args = cmd.match(/^(?:"[^"]*"|'[^']*'|(?!\s\d+[<>])[^"';&|\n<>])*/)[0];
    const parts = args.match(/"[^"]*"|'[^']*'|\S+/g) || [];
    const program = file(parts.shift() || '');
    const gitGrep = program === 'git' && parts[0] === 'grep';
    if (gitGrep) parts.shift();
    if (gitGrep || /^(rg|grep|ag)$/.test(program)) {
      while (parts.length && parts[0].startsWith('-')) {
        const flag = parts.shift();
        if (/^(--|-e|--regexp)$/.test(flag)) break;
        if (/^--regexp=|^-e./.test(flag)) return search(flag.replace(/^--regexp=|^-e/, ''));
        if (/^-[a-zA-Z]*[ABCm]$|^--(after-context|before-context|context|max-count|glob|iglob|type|type-not|threads|max-columns|include|exclude|exclude-dir|sort|sortr)$/.test(flag)
            || (program === 'rg' && /^-[gtTjM]$/.test(flag))) parts.shift();
      }
      return search(parts[0] || '');
    }
    const rest = parts.filter(p => !p.startsWith('-')).map(p => p.replace(/^['"]|['"]$/g, ''));
    if (/^(cat|head|tail|less|sed)$/.test(program)) return named('Reading', rest.at(-1) || '');
    if (program === 'git') return /\b(log|show|blame|reflog)\b/.test(args) ? 'Looking at the history' : 'Looking at the changes';
    if (/^(curl|wget)$/.test(program)) return 'Reading a web page';
    const test = [program, ...rest].find(p => /(?:^|[._-])test[._-]/i.test(file(p)));
    if (test) return named('Running the test', test);
    if (/\b(?:npm|pnpm|yarn|bun|go|cargo|make) (?:run )?test\b|\bpytest\b|--test\b/.test(args)) return 'Running tests';
    const name = /^(?:ba|z)?sh$|^(?:python3?|node|ruby)$/.test(program) ? rest[0] : program;
    return named('Running a command', name && /^[\w./~-]+$/.test(name) && name !== '__cv_out' ? name : '');
  }
  function words(action) {
    const [tool, input = ''] = action.split(/:\s+(.+)/s);
    switch (tool.toLowerCase().replace(/[ _-]/g, '')) {
      case 'grep': case 'glob': case 'grepsearch': case 'findbyname': return search(input);
      case 'read': case 'readfile': case 'viewfile': case 'listdir': case 'ls': case 'list': return named('Reading', input);
      case 'edit': case 'write': case 'multiedit': case 'notebookedit': case 'patch': case 'applypatch':
      case 'filechange': case 'writefile': case 'writetofile': case 'replacefilecontent': case 'multireplacefilecontent':
        return named('Editing', input || 'the code');
      case 'webfetch': case 'readurlcontent': case 'readbrowserpage': return 'Reading a web page';
      case 'websearch': case 'searchweb': return 'Searching the web';
      case 'agent': case 'task': case 'collabtoolcall': case 'invokesubagent': return 'Working with a helper';
      case 'writing': case 'agentmessage': return 'Writing its answer';
      case 'thinking': case 'reasoning': return 'Thinking';
      case 'bash': case 'command': case 'runcommand': case 'shell': return command(input);
      default:
        if (/^waiting (?:on card|for card)|^queued for the next batch/.test(action)) return 'Waiting for its turn to land';
        if (/^(?:waiting|running|the (?:replay judge|judge|fast resolver))\b/i.test(action)) return status(action);
        return command(input ? tool : action);
    }
  }
  function step(c, name) {
    const round = /^(?:fix (?:after review )?|review )(\d+)/i.exec(c.track?.label || '');
    if (c.step === 'lint') return 'Lint';
    if (c.step === 'fit') return 'Fit';
    if (c.step === 'review') return ('Review ' + (c.review || round?.[1] || '')).trim();
    if (c.step === 'fix') return ('Fix ' + (round?.[1] || '')).trim();
    return name || c.step;
  }
  function current(c) {
    const l = c.live;
    if (!l || (l.step && l.step !== c.step && !(l.step === 'landing' && c.step === 'waiting') &&
        !(l.step === 'tests' && c.step === 'proof'))) return null;
    if (l.action != null && typeof l.action !== 'string') throw new TypeError('Worker action must be text');
    return l;
  }
  function description(c, live) {
    if (live?.action) return words(live.action);
    if (c.track?.label === 'waiting for the landing turn') return 'Waiting for its turn to land';
    const detail = c.track?.reason || c.reason || c.track?.label;
    const round = /^(?:review \d+(?: of \d+| after the (?:test fix|rebuild))?|fix after (?:review \d+|failed tests)|tests(?: again| after the rebuild)?)$/i;
    return detail && !round.test(detail) && !/^(?:building|landing|lint)$/i.test(detail)
      ? status(detail) : 'Starting';
  }
  function clock(start, last, now) {
    const quiet = now - last;
    const warn = Number.isFinite(last) && quiet > 300000;
    const ms = warn ? quiet : Number.isFinite(start) ? Math.max(0, now - start) : null;
    const age = ms === null ? '' : ms < 60000 ? Math.floor(ms / 1000) + ' s' : Math.floor(ms / 60000) + ' min';
    return { warn, text: warn ? 'no output for ' + age : age };
  }
  globalThis.DASH_WORKER = { current, words, clock, step, description };
})();
