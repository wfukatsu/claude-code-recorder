import fs from 'node:fs';
import path from 'node:path';
import { homeDir } from './paths.js';

// The macOS app writes the same two files, and the engine reads them (Pauses.java): `paused` is there
// while recording is paused and holds the time it began; `pauses.log` has a line for each pause that
// ended. Reading a transcript, the engine leaves out what was written during one.
const marker = () => path.join(homeDir(), 'paused');
const log = () => path.join(homeDir(), 'pauses.log');

export function isPaused() {
  return fs.existsSync(marker());
}

export function pause() {
  try {
    fs.writeFileSync(marker(), `${new Date().toISOString()}\n`, { flag: 'wx', mode: 0o600 });
  } catch (error) {
    // Paused already: it has been since then.
    if (error.code !== 'EEXIST') throw error;
  }
}

export function resume() {
  if (!isPaused()) return;
  const written = new Date(fs.readFileSync(marker(), 'utf8').trim());
  // Up to 1.7.0, the file was empty.
  const began = Number.isNaN(written.getTime()) ? fs.statSync(marker()).mtime : written;
  // The line before the file goes, so that the pause is in one of the two at any time.
  fs.appendFileSync(log(), `${began.toISOString()} ${new Date().toISOString()}\n`, { mode: 0o600 });
  fs.rmSync(marker());
}
