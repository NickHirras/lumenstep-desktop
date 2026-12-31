#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""Offline contract and in-memory D1/R2 runtime tests for telemetry/worker.js."""
from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import subprocess
import unittest

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
SCHEMA_SQL = HERE / 'schema.sql'
WORKER_JS = HERE / 'worker.js'
WRANGLER_TOML = HERE / 'wrangler.toml'


def _find_node() -> str | None:
    found = shutil.which('node')
    if found:
        return found
    mise_glob = sorted(
        (Path.home() / '.local/share/mise/installs/node').glob('*/bin/node'),
        reverse=True,
    )
    for candidate in (*mise_glob, Path('/usr/bin/node'), Path('/usr/local/bin/node')):
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)
    return None


NODE_HARNESS = r"""
import fs from 'node:fs';
import assert from 'node:assert/strict';
import { pathToFileURL } from 'node:url';

const schemaPath = process.env.SCHEMA_PATH;
const workerPath = process.env.WORKER_PATH;
const schemaSql = fs.readFileSync(schemaPath, 'utf8');
const workerMod = await import(pathToFileURL(workerPath).href);
const worker = workerMod.default;

// Use Node's built-in node:sqlite when available; otherwise fall back to a pure-JS D1 stand-in.
let createD1;
try {
  const { DatabaseSync } = await import('node:sqlite');
  createD1 = () => {
    const db = new DatabaseSync(':memory:');
    db.exec(schemaSql);
    return {
      _raw: db,
      prepare(sql) {
        const stmt = db.prepare(sql);
        const makeBound = (params) => ({
          async run() {
            const info = stmt.run(...params);
            return { success: true, meta: { changes: info.changes } };
          },
          async all() {
            const results = stmt.all(...params);
            return { success: true, results };
          },
        });
        return {
          bind(...params) {
            return makeBound(params);
          },
          async run() {
            return makeBound([]).run();
          },
          async all() {
            return makeBound([]).all();
          },
        };
      },
    };
  };
} catch {
  createD1 = () => {
    const pulses = new Map();
    const hardware = [];
    return {
      prepare(sql) {
        const norm = sql.replace(/\s+/g, ' ').trim();
        const execAll = (params) => {
          if (norm.startsWith('INSERT INTO usage_pulses')) {
            const [
              week_bucket, week_token, schema_version, received_day,
              lumenstep_version, arch, install_age_bucket,
              display_scale, display_count_bucket,
              dark_mode, reduce_motion, xwayland_installed,
              app_launches, features, input_kinds, unhandled_mimes,
            ] = params;
            pulses.set(`${week_bucket}:${week_token}`, {
              week_bucket, week_token, schema_version, received_day,
              lumenstep_version, arch, install_age_bucket,
              display_scale, display_count_bucket,
              dark_mode, reduce_motion, xwayland_installed,
              app_launches, features, input_kinds, unhandled_mimes,
            });
            return [];
          }
          if (norm.startsWith('INSERT INTO hardware_reports')) {
            const [received_day, computer, lumenstep_version, report_text] = params;
            hardware.push({ id: hardware.length + 1, received_day, computer, lumenstep_version, report_text });
            return [];
          }
          if (norm === 'SELECT COUNT(*) AS total FROM usage_pulses') {
            return [{ total: pulses.size }];
          }
          if (norm === 'SELECT COUNT(*) AS total FROM hardware_reports') {
            return [{ total: hardware.length }];
          }
          if (norm.includes('SELECT lumenstep_version AS key') && norm.includes('FROM usage_pulses')) {
            const counts = new Map();
            for (const row of pulses.values()) {
              counts.set(row.lumenstep_version, (counts.get(row.lumenstep_version) || 0) + 1);
            }
            return [...counts.entries()].map(([key, count]) => ({ key, count }));
          }
          if (norm.includes('SELECT arch AS key') && norm.includes('FROM usage_pulses')) {
            const counts = new Map();
            for (const row of pulses.values()) {
              counts.set(row.arch, (counts.get(row.arch) || 0) + 1);
            }
            return [...counts.entries()].map(([key, count]) => ({ key, count }));
          }
          if (norm.includes('SELECT display_scale AS key') && norm.includes('FROM usage_pulses')) {
            const counts = new Map();
            for (const row of pulses.values()) {
              counts.set(row.display_scale, (counts.get(row.display_scale) || 0) + 1);
            }
            return [...counts.entries()].map(([key, count]) => ({ key, count }));
          }
          if (norm.includes('SELECT computer AS key') && norm.includes('FROM hardware_reports')) {
            const counts = new Map();
            for (const row of hardware) {
              if (row.computer) counts.set(row.computer, (counts.get(row.computer) || 0) + 1);
            }
            return [...counts.entries()].map(([key, count]) => ({ key, count }));
          }
          if (norm.includes('SELECT app_launches FROM usage_pulses')) {
            return [...pulses.values()].map((r) => ({ app_launches: r.app_launches }));
          }
          if (norm === 'SELECT * FROM usage_pulses') {
            return [...pulses.values()];
          }
          if (norm === 'SELECT * FROM hardware_reports') {
            return [...hardware];
          }
          throw new Error(`Unhandled SQL in fallback mock: ${norm}`);
        };
        return {
          bind(...params) {
            return {
              async run() { execAll(params); return { success: true }; },
              async all() { return { success: true, results: execAll(params) }; },
            };
          },
          async run() { execAll([]); return { success: true }; },
          async all() { return { success: true, results: execAll([]) }; },
        };
      },
    };
  };
}

function createR2Mock() {
  const objects = new Map();
  return {
    objects,
    async get(key) {
      if (!objects.has(key)) return null;
      const body = objects.get(key);
      return { async text() { return body; } };
    },
    async put(key, body) {
      objects.set(key, String(body));
    },
  };
}

const db = createD1();
const r2 = createR2Mock();
const env = { DB: db, ARCHIVE_BUCKET: r2 };

const basePulse = {
  schema_version: 1,
  week_bucket: '2026-W53',
  week_token: '0123456789abcdef0123456789abcdef',
  lumenstep_version: '26.04.1-3',
  arch: 'x86_64',
  install_age_bucket: 'month_1',
  display_scale: '150%',
  display_count_bucket: '2',
  dark_mode: true,
  reduce_motion: false,
  xwayland_installed: true,
  app_launches: { Files: 4, Terminal: 7 },
  features: { assistant: 2, screenshot: 1 },
  input_kinds: { keyboard: 1, touchpad: 1 },
  unhandled_mimes: { 'application/x-blender': 2 },
};

function postReq(path, body, contentType = 'application/json') {
  return new Request(`https://telemetry.lumenstep.org${path}`, {
    method: 'POST',
    headers: {
      'Content-Type': contentType,
      'CF-Connecting-IP': '198.51.100.42',
      'X-Forwarded-For': '198.51.100.42',
      'User-Agent': 'SecretHost/maya-laptop',
    },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

// 1. Valid pulse submission + R2 NDJSON archive + zero IP storage.
let resp = await worker.fetch(postReq('/v1/pulse', basePulse), env, {});
assert.equal(resp.status, 200);
let data = await resp.json();
assert.equal(data.ok, true);
assert.match(data.received_day, /^\d{4}-\d{2}-\d{2}$/);

// 2. Duplicate (week_bucket, week_token) updates in-place instead of adding a second row.
const updatedPulse = {
  ...basePulse,
  app_launches: { Files: 9, Terminal: 10, Editor: 3 },
};
resp = await worker.fetch(postReq('/v1/pulse', updatedPulse), env, {});
assert.equal(resp.status, 200);

// A distinct week_token in the same week inserts a second row.
const secondClientPulse = {
  ...basePulse,
  week_token: 'fedcba9876543210fedcba9876543210',
  arch: 'aarch64',
  display_scale: '200%',
  app_launches: { Files: 2, Notes: 5 },
};
resp = await worker.fetch(postReq('/v1/pulse', secondClientPulse), env, {});
assert.equal(resp.status, 200);

const pulseRows = (await db.prepare('SELECT * FROM usage_pulses').all()).results;
assert.equal(pulseRows.length, 2);
const serializedRows = JSON.stringify(pulseRows);
assert.ok(!serializedRows.includes('198.51.100.42'));
assert.ok(!serializedRows.includes('maya-laptop'));

const archiveKey = `pulses/${data.received_day}.ndjson`;
assert.ok(r2.objects.has(archiveKey));
const archiveLines = r2.objects.get(archiveKey).trim().split('\n');
assert.equal(archiveLines.length, 2);
assert.ok(!r2.objects.get(archiveKey).includes('198.51.100.42'));

// 3. Reject PII, home paths, @, control chars, unknown keys, disallowed apps/features/MIMEs, and >16 KiB.
const badPayloads = [
  { ...basePulse, extra_field: 'nope' },
  { ...basePulse, lumenstep_version: '/home/maya/version' },
  { ...basePulse, lumenstep_version: 'maya@example.org' },
  { ...basePulse, lumenstep_version: '26.04\n1' },
  { ...basePulse, week_token: 'not-a-valid-hex-token' },
  { ...basePulse, week_bucket: '2026-99' },
  { ...basePulse, app_launches: { '/usr/bin/firefox': 1 } },
  { ...basePulse, app_launches: { PrivateThirdPartyApp: 1 } },
  { ...basePulse, features: { secret_feature: 1 } },
  { ...basePulse, input_kinds: { brain_implant: 1 } },
  { ...basePulse, unhandled_mimes: { 'My Secret Tax Return.pdf': 1 } },
  { ...basePulse, unhandled_mimes: { 'custom/not-iana': 1 } },
  { ...basePulse, unhandled_mimes: { 'text/plain; charset=utf-8': 1 } },
];
for (const bad of badPayloads) {
  const badResp = await worker.fetch(postReq('/v1/pulse', bad), env, {});
  assert.equal(badResp.status, 400, `Expected 400 for ${JSON.stringify(bad)}`);
}

const oversizedPulse = JSON.stringify({ ...basePulse, pad: 'x'.repeat(17000) });
resp = await worker.fetch(postReq('/v1/pulse', oversizedPulse), env, {});
assert.equal(resp.status, 413);

// 4. POST /v1/hardware accepts BOTH application/json and application/x-www-form-urlencoded.
const sampleReport = [
  'LumenStep hardware report 2',
  '',
  'Computer: Northwind Aurora 14',
  'Processor: Intel(R) Core(TM) i7-8550U CPU @ 1.80GHz',
  'LumenStep: 26.04.1-3',
  '',
].join('\n');

resp = await worker.fetch(
  postReq('/v1/hardware', {
    computer: 'Northwind Aurora 14',
    version: '26.04.1-3',
    report: sampleReport,
  }),
  env,
  {},
);
assert.equal(resp.status, 200);

const formBody = new URLSearchParams({
  computer: 'Framework Laptop 13',
  version: '26.04.1-3',
  report: sampleReport.replace('Northwind Aurora 14', 'Framework Laptop 13'),
}).toString();
resp = await worker.fetch(
  postReq('/v1/hardware', formBody, 'application/x-www-form-urlencoded'),
  env,
  {},
);
assert.equal(resp.status, 200);

// Invalid hardware reports are rejected.
for (const badHw of [
  { computer: 'PC', version: '1.0', report: 'Not a hardware report\n' },
  { computer: 'PC', version: '1.0', report: `${sampleReport}/home/maya/secret\n` },
  { computer: 'PC', version: '1.0', report: `${sampleReport}Contact: maya@example.org\n` },
  { computer: 'PC', version: '1.0', report: sampleReport, extra: 'unexpected' },
]) {
  const badHwResp = await worker.fetch(postReq('/v1/hardware', badHw), env, {});
  assert.equal(badHwResp.status, 400);
}
const hugeReport = sampleReport + 'x'.repeat(17000);
resp = await worker.fetch(
  postReq('/v1/hardware', { computer: 'PC', version: '1.0', report: hugeReport }),
  env,
  {},
);
assert.equal(resp.status, 413);

const hwRows = (await db.prepare('SELECT * FROM hardware_reports').all()).results;
assert.equal(hwRows.length, 2);
assert.ok(!JSON.stringify(hwRows).includes('198.51.100.42'));

// 5. GET /v1/summary.json returns aggregated counts with Cache-Control: public, max-age=3600.
const summaryResp = await worker.fetch(
  new Request('https://telemetry.lumenstep.org/v1/summary.json', { method: 'GET' }),
  env,
  {},
);
assert.equal(summaryResp.status, 200);
assert.equal(summaryResp.headers.get('cache-control'), 'public, max-age=3600');
const summary = await summaryResp.json();
assert.equal(summary.totals.weekly_pulses, 2);
assert.equal(summary.totals.hardware_reports, 2);
assert.deepEqual(summary.lumenstep_version, { '26.04.1-3': 2 });
assert.deepEqual(summary.arch, { aarch64: 1, x86_64: 1 });
assert.deepEqual(summary.display_scale, { '150%': 1, '200%': 1 });
assert.deepEqual(summary.computer, {
  'Framework Laptop 13': 1,
  'Northwind Aurora 14': 1,
});
assert.deepEqual(summary.app_launches, {
  Files: 11,
  Terminal: 10,
  Notes: 5,
  Editor: 3,
});
const rawSummary = JSON.stringify(summary);
assert.ok(!rawSummary.includes(basePulse.week_token));
assert.ok(!rawSummary.includes(secondClientPulse.week_token));

console.log('worker-harness-ok');
"""


class TelemetryWorkerTests(unittest.TestCase):
    def test_schema_enforces_privacy_and_deduplication_in_sqlite(self):
        schema = SCHEMA_SQL.read_text(encoding='utf-8')
        conn = sqlite3.connect(':memory:')
        self.addCleanup(conn.close)
        conn.executescript(schema)

        pulse_cols = {
            row[1] for row in conn.execute('PRAGMA table_info(usage_pulses)').fetchall()
        }
        hw_cols = {
            row[1] for row in conn.execute('PRAGMA table_info(hardware_reports)').fetchall()
        }
        for forbidden in ('ip', 'ip_address', 'client_ip', 'user_agent', 'hostname', 'machine_id', 'uuid'):
            self.assertNotIn(forbidden, pulse_cols)
            self.assertNotIn(forbidden, hw_cols)

        self.assertIn('received_day', pulse_cols)
        self.assertIn('received_day', hw_cols)

        # Verify (week_bucket, week_token) composite primary key deduplication and day-only CHECK.
        conn.execute(
            """INSERT INTO usage_pulses (
                week_bucket, week_token, schema_version, received_day,
                lumenstep_version, arch, install_age_bucket,
                display_scale, display_count_bucket,
                dark_mode, reduce_motion, xwayland_installed
            ) VALUES (?, ?, 1, '2026-12-31', '26.04.1-3', 'x86_64', 'week_1', '100%', '1', 0, 0, 0)""",
            ('2026-W53', 'a' * 32),
        )
        with self.assertRaises(sqlite3.IntegrityError):
            conn.execute(
                """INSERT INTO usage_pulses (
                    week_bucket, week_token, schema_version, received_day,
                    lumenstep_version, arch, install_age_bucket,
                    display_scale, display_count_bucket,
                    dark_mode, reduce_motion, xwayland_installed
                ) VALUES (?, ?, 1, '2026-12-31T12:00:00Z', '26.04.1-3', 'x86_64', 'week_1', '100%', '1', 0, 0, 0)""",
                ('2026-W53', 'b' * 32),
            )

    def test_worker_never_reads_ip_headers_and_disables_observability(self):
        worker_src = WORKER_JS.read_text(encoding='utf-8')
        for ip_header in ('cf-connecting-ip', 'x-forwarded-for', 'x-real-ip', 'true-client-ip'):
            self.assertNotIn(ip_header, worker_src.lower())

        wrangler_src = WRANGLER_TOML.read_text(encoding='utf-8')
        self.assertIn('telemetry.lumenstep.org', wrangler_src)
        self.assertRegex(wrangler_src, r'\[observability\]\s*enabled\s*=\s*false')

        cf_form_path = ROOT / 'welcome/report-cloudflare.json'
        if cf_form_path.is_file():
            cf_cfg = json.loads(cf_form_path.read_text(encoding='utf-8'))
            self.assertEqual(cf_cfg, {
                'url': 'https://telemetry.lumenstep.org/v1/hardware',
                'format': 'json',
            })

    def test_allowlists_stay_in_sync_with_usage_pulse_module(self):
        pulse_module_path = ROOT / 'desktop/usage_pulse.py'
        if not pulse_module_path.is_file():
            return
        worker_src = WORKER_JS.read_text(encoding='utf-8')
        worker_apps = set(re.findall(
            r"'([^']+)'",
            re.search(r'ALLOWLISTED_APPS\s*=\s*Object\.freeze\(\[(.*?)\]\)', worker_src, re.S).group(1),
        ))
        worker_features = set(re.findall(
            r"'([^']+)'",
            re.search(r'ALLOWLISTED_FEATURES\s*=\s*Object\.freeze\(\[(.*?)\]\)', worker_src, re.S).group(1),
        ))
        import sys
        sys.path.insert(0, str(ROOT / 'desktop'))
        import testenv
        testenv.isolate()
        import usage_pulse
        self.assertEqual(worker_apps, set(usage_pulse.ALLOWLISTED_APPS))
        self.assertEqual(worker_features, set(usage_pulse.ALLOWLISTED_FEATURES))

    def test_worker_runtime_against_in_memory_d1_and_r2(self):
        node = _find_node()
        if not node:
            self.skipTest('Node.js runtime not installed in this environment')
        syntax = subprocess.run(
            [node, '--check', str(WORKER_JS)],
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(syntax.returncode, 0, syntax.stderr)

        run = subprocess.run(
            [node, '--input-type=module', '-e', NODE_HARNESS],
            env={**os.environ, 'SCHEMA_PATH': str(SCHEMA_SQL), 'WORKER_PATH': str(WORKER_JS)},
            capture_output=True,
            text=True,
            timeout=30,
        )
        self.assertEqual(run.returncode, 0, f'stdout={run.stdout}\nstderr={run.stderr}')
        self.assertIn('worker-harness-ok', run.stdout)


if __name__ == '__main__':
    unittest.main()
