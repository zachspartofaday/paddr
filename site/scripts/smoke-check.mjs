import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const siteRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const distDir = path.join(siteRoot, 'dist');
const indexPath = path.join(distDir, 'index.html');
const licensesPath = path.join(distDir, 'third-party-licenses.md');

function fail(message) {
  throw new Error(`Site smoke check failed: ${message}`);
}

function checkBuiltArtifacts() {
  if (!fs.existsSync(indexPath)) {
    fail('dist/index.html is missing. Run `npm run build` first.');
  }
  if (!fs.existsSync(licensesPath)) {
    fail('dist/third-party-licenses.md is missing.');
  }
  const licenses = fs.readFileSync(licensesPath, 'utf8');
  assert.ok(licenses.trim().length > 0, 'third-party-licenses.md must not be empty');

  const html = fs.readFileSync(indexPath, 'utf8');

  // Classic tags for direct file:// opening: no module scripts or crossorigin attributes.
  assert.ok(!/<script\b[^>]*type="module"/i.test(html), 'dist/index.html must not use type="module"');
  assert.ok(!/\bcrossorigin\b/i.test(html), 'dist/index.html must not include crossorigin attributes');

  // Verify every referenced local asset exists and no external scripts/stylesheets/fonts are loaded.
  const tagAttrPattern = /<(script|link|img|source|a)\b([^>]*)>/gi;
  let scriptCount = 0;
  let stylesheetCount = 0;
  for (const match of html.matchAll(tagAttrPattern)) {
    const tag = match[1].toLowerCase();
    const attrs = match[2];
    const relMatch = attrs.match(/\brel="([^"]+)"/i);
    const rel = relMatch ? relMatch[1].toLowerCase() : '';

    for (const attrName of ['src', 'href', 'srcset']) {
      const attrMatch = attrs.match(new RegExp(`\\b${attrName}="([^"]+)"`, 'i'));
      if (!attrMatch) continue;
      const rawValue = attrMatch[1].trim();
      const candidates =
        attrName === 'srcset'
          ? rawValue.split(',').map((entry) => entry.trim().split(/\s+/)[0])
          : [rawValue];

      for (const ref of candidates) {
        if (!ref || ref.startsWith('#') || ref.startsWith('mailto:')) continue;
        if (/^https?:\/\//i.test(ref)) {
          if (tag === 'script' || (tag === 'link' && (rel === 'stylesheet' || rel === 'preload'))) {
            fail(`External ${tag} asset is forbidden: ${ref}`);
          }
          continue;
        }
        const resolved = path.resolve(distDir, ref);
        if (!fs.existsSync(resolved)) {
          fail(`Missing local asset referenced by <${tag} ${attrName}="${ref}">`);
        }
        if (tag === 'script') scriptCount += 1;
        if (tag === 'link' && rel === 'stylesheet') stylesheetCount += 1;
      }
    }
  }
  assert.ok(scriptCount >= 1, 'Expected at least one built script in dist/index.html');
  assert.ok(stylesheetCount >= 1, 'Expected at least one built stylesheet in dist/index.html');

  // Static no-JS safety checks.
  assert.ok(!/class="[^"]*\bis-armed\b/.test(html), 'Steps must not start armed in static markup');
  assert.ok(!/class="[^"]*\bis-in\b/.test(html), 'Steps must not start revealed-animated in static markup');
  assert.ok(/<[a-z]+\b[^>]*class="[^"]*\bappearance\b[^"]*"[^>]*\bhidden\b/i.test(html),
    'Appearance switch must be hidden until JS runs');
  assert.ok(/<picture\b[\s\S]*?<source\b[^>]*srcset="[^"]+"[^>]*prefers-color-scheme:\s*dark[\s\S]*?<img\b[^>]*src="[^"]+"/i.test(html)
    || /<picture\b[\s\S]*?<source\b[^>]*prefers-color-scheme:\s*dark[^>]*srcset="[^"]+"[\s\S]*?<img\b[^>]*src="[^"]+"/i.test(html),
    'Window image must provide both dark <source> and light <img> in static markup');
}

function makeMediaQueryList(initialMatches) {
  const listeners = new Set();
  const mql = {
    matches: initialMatches,
    addEventListener(type, fn) {
      if (type === 'change') listeners.add(fn);
    },
    removeEventListener(type, fn) {
      if (type === 'change') listeners.delete(fn);
    },
    setMatches(next) {
      if (mql.matches === next) return;
      mql.matches = next;
      for (const fn of [...listeners]) fn({ matches: next });
    }
  };
  return mql;
}

function makeClassList(initial = []) {
  const set = new Set(initial);
  return {
    add: (...names) => names.forEach((name) => set.add(name)),
    remove: (...names) => names.forEach((name) => set.delete(name)),
    contains: (name) => set.has(name),
    list: () => [...set]
  };
}

class FakeElement extends EventTarget {}

function makeElement(tagName, { classes = [], attrs = {}, dataset = {}, children = [], animationsLog = null } = {}) {
  const listeners = new Map();
  const attrMap = new Map(Object.entries(attrs));
  const el = Object.assign(new FakeElement(), {
    tagName: tagName.toUpperCase(),
    classList: makeClassList(classes),
    dataset: { ...dataset },
    style: {},
    hidden: attrMap.has('hidden'),
    checked: false,
    value: attrMap.get('value') ?? '',
    children: [...children],
    getAttribute: (name) => (attrMap.has(name) ? attrMap.get(name) : null),
    setAttribute: (name, value) => attrMap.set(name, String(value)),
    append: (...nodes) => el.children.push(...nodes),
    decode: () => Promise.resolve(),
    addEventListener(type, fn) {
      if (!listeners.has(type)) listeners.set(type, new Set());
      listeners.get(type).add(fn);
    },
    removeEventListener(type, fn) {
      listeners.get(type)?.delete(fn);
    },
    dispatchEvent(type, event = {}) {
      for (const fn of [...(listeners.get(type) ?? [])]) fn(event);
    },
    querySelector(selector) {
      return el.querySelectorAll(selector)[0] ?? null;
    },
    querySelectorAll(selector) {
      const results = [];
      const visit = (node) => {
        for (const child of node.children ?? []) {
          if (matchesSelector(child, selector)) results.push(child);
          visit(child);
        }
      };
      visit(el);
      return results;
    },
    animate(keyframes, options) {
      let resolveFinished;
      const finished = new Promise((resolve) => {
        resolveFinished = resolve;
      });
      const anim = {
        keyframes,
        options,
        playState: 'running',
        currentTime: 0,
        startTime: 0,
        finished,
        onfinish: null,
        cancelled: false,
        cancel() {
          if (anim.cancelled) return;
          anim.cancelled = true;
          anim.playState = 'idle';
          resolveFinished();
        },
        finish() {
          anim.playState = 'finished';
          if (typeof anim.onfinish === 'function') anim.onfinish();
          resolveFinished();
        },
        pause() {
          anim.playState = 'paused';
        },
        play() {
          anim.playState = 'running';
        },
        commitStyles() {}
      };
      animationsLog?.push(anim);
      return anim;
    }
  });
  return el;
}

function matchesSelector(node, selector) {
  const inputMatch = selector.match(/^input\[value="([^"]+)"\]$/);
  if (inputMatch) {
    return node.tagName === 'INPUT' && node.getAttribute('value') === inputMatch[1];
  }
  if (selector === '.zg__zones > *') {
    return node.classList.contains('zg__zone-item');
  }
  if (selector.startsWith('.')) {
    return node.classList.contains(selector.slice(1));
  }
  return node.tagName === selector.toUpperCase();
}

async function checkInteractiveBehaviors() {
  const animations = [];
  const activeTimers = new Map();
  let nextTimerId = 1;

  const darkScheme = makeMediaQueryList(true);
  const reducedMotion = makeMediaQueryList(false);

  // Build minimal DOM covering appearance switch, install steps, and pointer/gyro preview rows.
  const lightRadio = makeElement('input', { attrs: { type: 'radio', value: 'light' } });
  const darkRadio = makeElement('input', { attrs: { type: 'radio', value: 'dark' } });
  const appearanceControl = makeElement('fieldset', {
    classes: ['appearance'],
    attrs: { hidden: '' },
    children: [lightRadio, darkRadio]
  });
  const sourceEl = makeElement('source', { attrs: { srcset: './assets/window-dark.png' } });
  const imgEl = makeElement('img', { attrs: { src: './assets/window-light.png', width: '996', height: '788' } });
  const frameEl = makeElement('div', { classes: ['window__frame'], children: [sourceEl, imgEl] });

  const stepsEl = makeElement('ol', { classes: ['steps'] });

  const gyroBody = makeElement('g', { classes: ['pv-body'], animationsLog: animations });
  const gyroCursor = makeElement('g', { classes: ['pv-cursor'], animationsLog: animations });
  const gyroDrawing = makeElement('svg', {
    classes: ['pv'],
    dataset: { preview: 'gyro' },
    children: [gyroBody, gyroCursor]
  });
  const gyroRow = makeElement('tr', { children: [gyroDrawing] });

  const intersectionCallbacks = [];
  class FakeIntersectionObserver {
    constructor(callback) {
      this.callback = callback;
      this.targets = new Set();
      intersectionCallbacks.push(this);
    }
    observe(target) {
      this.targets.add(target);
    }
    unobserve(target) {
      this.targets.delete(target);
    }
    disconnect() {
      this.targets.clear();
    }
    trigger(target) {
      if (!this.targets.has(target)) return;
      this.callback([{ target, isIntersecting: true }]);
    }
  }

  const fakeWindow = {
    matchMedia(query) {
      if (query.includes('prefers-color-scheme: dark')) return darkScheme;
      if (query.includes('prefers-reduced-motion: reduce')) return reducedMotion;
      return makeMediaQueryList(false);
    },
    getComputedStyle() {
      return {
        getPropertyValue: () => '',
        translate: 'none',
        rotate: 'none',
        scale: 'none',
        opacity: '1'
      };
    },
    setTimeout(fn, delay) {
      const id = nextTimerId++;
      activeTimers.set(id, { fn, delay });
      return id;
    },
    clearTimeout(id) {
      activeTimers.delete(id);
    },
    IntersectionObserver: FakeIntersectionObserver
  };

  const fakeDocument = {
    createElement: (tag) => makeElement(tag, { animationsLog: animations }),
    querySelector(selector) {
      if (selector === '.appearance') return appearanceControl;
      if (selector === '.window__frame') return frameEl;
      if (selector === '.steps') return stepsEl;
      return null;
    },
    querySelectorAll(selector) {
      if (selector === '.sheet--previews tbody tr') return [gyroRow];
      return [];
    }
  };

  globalThis.window = fakeWindow;
  globalThis.document = fakeDocument;
  globalThis.IntersectionObserver = FakeIntersectionObserver;
  globalThis.getComputedStyle = fakeWindow.getComputedStyle;
  globalThis.Element = FakeElement;
  globalThis.HTMLElement = FakeElement;
  globalThis.SVGElement = FakeElement;
  globalThis.NodeList = class FakeNodeList {};

  const { setUpAppearance } = await import('../src/appearance.js');
  const { setUpSteps } = await import('../src/steps.js');
  const { setUpPreviews } = await import('../src/previews.js');

  // 1. Appearance toggle
  setUpAppearance();
  assert.equal(appearanceControl.hidden, false, 'Appearance control should become visible');
  assert.equal(appearanceControl.dataset.selected, 'dark', 'Should default to system dark appearance');
  assert.equal(frameEl.classList.contains('is-other'), false);
  appearanceControl.dispatchEvent('change', { target: { value: 'light' } });
  await Promise.resolve();
  await Promise.resolve();
  assert.equal(appearanceControl.dataset.selected, 'light');
  assert.equal(frameEl.classList.contains('is-other'), true, 'Selecting opposite appearance adds .is-other');
  darkScheme.setMatches(false);
  await Promise.resolve();
  assert.equal(appearanceControl.dataset.selected, 'light');
  assert.equal(frameEl.classList.contains('is-other'), false, 'System appearance change resets .is-other');

  // 2. Steps Reduce Motion toggle after load
  setUpSteps(reducedMotion);
  assert.equal(stepsEl.classList.contains('is-armed'), true, 'Steps arm when motion is enabled');
  reducedMotion.setMatches(true);
  assert.equal(stepsEl.classList.contains('is-armed'), false, 'Enabling Reduce Motion disarms steps immediately');
  assert.equal(stepsEl.classList.contains('is-in'), false, 'Disarming steps must not start animated reveal');
  reducedMotion.setMatches(false);

  // 3. Previews mid-playback and queued-timer cancellation when Reduce Motion turns on
  setUpPreviews(reducedMotion);

  // Queue an arrival timer via IntersectionObserver, let the 40ms batch schedule
  // the per-row staggered arrival timer, then cancel it with Reduce Motion.
  for (const observer of intersectionCallbacks) observer.trigger(gyroRow);
  assert.ok(activeTimers.size > 0, 'inView should schedule batch arrival timer');
  for (const [id, timer] of [...activeTimers.entries()]) {
    activeTimers.delete(id);
    timer.fn();
  }
  assert.ok(activeTimers.size > 0, 'startArrivals should schedule staggered row timer');
  reducedMotion.setMatches(true);
  assert.equal(activeTimers.size, 0, 'Enabling Reduce Motion must clear pending arrival timers');

  // Turn Reduce Motion back off, trigger playback via click, then turn Reduce Motion on mid-playback.
  reducedMotion.setMatches(false);
  gyroRow.dispatchEvent('click');
  assert.ok(animations.length > 0, 'Clicking preview row must start WAAPI animations');
  assert.ok(animations.every((a) => !a.cancelled), 'Animations start uncancelled');

  reducedMotion.setMatches(true);
  assert.ok(animations.every((a) => a.cancelled), 'Enabling Reduce Motion mid-playback must cancel every active animation');

  // While Reduce Motion is enabled, clicks must not start new animations.
  const countAfterCancel = animations.length;
  gyroRow.dispatchEvent('click');
  assert.equal(animations.length, countAfterCancel, 'Clicks during Reduce Motion must not animate');

  // Turning Reduce Motion back off allows replaying cleanly (playing flag was reset),
  // and the cancelled prior playback's microtask must not clear `playing` for the new run.
  reducedMotion.setMatches(false);
  gyroRow.dispatchEvent('click');
  const countAfterReplay = animations.length;
  assert.ok(countAfterReplay > countAfterCancel, 'Playback must recover after Reduce Motion is turned back off');
  await Promise.resolve();
  await Promise.resolve();
  gyroRow.dispatchEvent('click');
  assert.equal(
    animations.length,
    countAfterReplay,
    'Cancelled playback microtask must not reset playing state on a newer playback'
  );
}

checkBuiltArtifacts();
await checkInteractiveBehaviors();
console.log('Site smoke check passed: built assets, no-JS fallback, appearance toggle, and Reduce Motion cancellation verified.');
