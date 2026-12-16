import path from 'node:path';

// The engine reads database.properties with java.util.Properties, where a backslash escapes the next
// character and any byte is a Latin-1 character. This is the part of that format ccrec needs.

const SQLITE = 'jdbc:sqlite:';

/** A value as java.util.Properties reads it back unchanged. */
export function escapeValue(value) {
  return value
    .replace(/\\/g, '\\\\')
    .replace(/^ /, '\\ ')
    .replace(/[^\x20-\x7e]/g, (unit) => `\\u${unit.charCodeAt(0).toString(16).padStart(4, '0')}`);
}

function unescape(text) {
  return text.replace(/\\(?:u([0-9a-fA-F]{4})|([^]))/g, (_, code, char) => {
    if (code) return String.fromCharCode(parseInt(code, 16));
    if (char === 'u') throw new Error('malformed \\uxxxx escape');
    return { t: '\t', n: '\n', r: '\r', f: '\f' }[char] ?? char;
  });
}

/** The entries of a properties file, as java.util.Properties reads them. Throws where it would. */
export function parseProperties(text) {
  const entries = {};
  // A line that ends in an odd number of backslashes goes on in the next one.
  const lines = text.split(/\r\n|\r|\n/);
  for (let i = 0; i < lines.length; i++) {
    let line = lines[i].replace(/^[ \t\f]+/, '');
    if (line === '' || line.startsWith('#') || line.startsWith('!')) continue;
    while (/(?:^|[^\\])(?:\\\\)*\\$/.test(line)) {
      line = line.slice(0, -1) + (lines[++i] ?? '').replace(/^[ \t\f]+/, '');
    }
    const [, key, value] = /^((?:\\[^]|[^\\=: \t\f])*)[ \t\f]*[=:]?[ \t\f]*([^]*)$/.exec(line);
    entries[unescape(key)] = unescape(value);
  }
  return entries;
}

/** The JDBC URL of a SQLite file. Forward slashes work on Windows too, and need no escaping. */
export function sqliteUrl(file, platform = process.platform) {
  return `${SQLITE}${platform === 'win32' ? file.replace(/\\/g, '/') : file}?busy_timeout=10000`;
}

/**
 * What is wrong with where a configuration records, or null. A relative SQLite path is one database
 * per folder Claude Code is started in; a Windows path written with single backslashes is read as one.
 */
export function databaseProblem(text, platform = process.platform) {
  let url;
  try {
    url = parseProperties(text)['scalar.db.contact_points'] ?? '';
  } catch (error) {
    return error.message;
  }
  if (!url.startsWith(SQLITE)) return null;
  const file = url.slice(SQLITE.length).replace(/\?[^]*$/, '').replace(/^file:/, '');
  const absolute = platform === 'win32' ? path.win32.isAbsolute(file) : path.posix.isAbsolute(file);
  return absolute ? null : `the SQLite path is read as "${file}", which is not absolute; on Windows write it with /`;
}
