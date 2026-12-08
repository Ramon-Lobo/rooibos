import { expect } from 'chai';
import * as fs from 'fs';
import * as os from 'os';
import * as path from 'path';
import { spawn, spawnSync } from 'child_process';
import * as JSZip from 'jszip';

/**
 * Golden comparison of the on-engine coverage output (the LCOV printed by the generated
 * CodeCoverage task + Coverage.bs) for the fixture in test-project-golden/. The expected files
 * were produced by the pre-lean implementation (the task holding the parsed model), so they
 * pin that the lean task + rebuildModel print byte-identical LCOV for the same hits, in both
 * hit-count modes (including the else-if ladder's else arms).
 *
 * It needs a BrightScript engine, which is not a dependency of this repo: set
 * ROOIBOS_GOLDEN_BRS_CLI to a brs-node `bin/brs.cli.js` (any @ramonlobo/brs-node release) and
 * run `npm run build` first. Without it the spec is skipped.
 */
const brsCli = process.env.ROOIBOS_GOLDEN_BRS_CLI;
const root = path.resolve(__dirname, '../../..');
const fixture = path.join(root, 'test-project-golden');

function addDir(zip: JSZip, dir: string, prefix = '') {
    for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
        const full = path.join(dir, entry.name);
        if (entry.isDirectory()) {
            addDir(zip, full, prefix + entry.name + '/');
        } else {
            zip.file(prefix + entry.name, fs.readFileSync(full));
        }
    }
}

/** Runs the engine on a package and resolves with its stdout once Rooibos prints its shutdown marker (the engine process itself does not exit). */
function runEngine(cli: string, zipPath: string): Promise<string> {
    return new Promise((resolve, reject) => {
        const child = spawn(process.execPath, [cli, zipPath], { stdio: ['ignore', 'pipe', 'ignore'] });
        let out = '';
        const timer = setTimeout(() => {
            child.kill('SIGKILL');
            reject(new Error('engine timed out'));
        }, 120000);
        child.stdout.on('data', (chunk) => {
            out += chunk.toString();
            if (out.includes('[Rooibos Shutdown]')) {
                clearTimeout(timer);
                child.kill('SIGKILL');
                resolve(out);
            }
        });
        child.on('error', reject);
    });
}

describe('coverage output golden (engine)', function () {
    this.timeout(180000);

    for (const mode of ['first', 'exact']) {
        const run = brsCli && fs.existsSync(path.join(root, 'dist/plugin.js')) ? it : it.skip;
        run(`prints the pre-lean LCOV byte for byte in ${mode} mode`, async () => {
            const work = fs.mkdtempSync(path.join(os.tmpdir(), 'rooibos-golden-'));
            try {
                const staging = path.join(work, 'staging');
                const config = JSON.parse(fs.readFileSync(path.join(fixture, 'bsconfig.json'), 'utf8'));
                config.rootDir = fixture;
                config.stagingDir = staging;
                config.plugins = [path.join(root, 'dist/plugin.js')];
                config.rooibos.coverageHitCounts = mode;
                const configPath = path.join(work, 'bsconfig.json');
                fs.writeFileSync(configPath, JSON.stringify(config));
                const bsc = spawnSync(process.execPath, [path.join(root, 'node_modules/brighterscript/dist/cli.js'), '--project', configPath], { encoding: 'utf8' });
                expect(bsc.status, bsc.stdout + bsc.stderr).to.equal(0);

                const zip = new JSZip();
                addDir(zip, staging);
                const zipPath = path.join(work, 'pkg.zip');
                fs.writeFileSync(zipPath, await zip.generateAsync({ type: 'nodebuffer' }));

                const stdout = await runEngine(brsCli, zipPath);
                const out = stdout.split('\n');
                const start = out.findIndex(l => l.includes('+-=-coverage:start'));
                const end = out.findIndex(l => l.includes('+-=-coverage:end'));
                expect(start, 'no LCOV block in engine output').to.be.greaterThan(-1);
                expect(end).to.be.greaterThan(start);
                const lcov = out.slice(start + 1, end).join('\n') + '\n';
                const expected = fs.readFileSync(path.join(fixture, `expected-${mode}.lcov.info`), 'utf8');
                expect(lcov).to.equal(expected);
            } finally {
                fs.rmSync(work, { recursive: true, force: true });
            }
        });
    }
});
