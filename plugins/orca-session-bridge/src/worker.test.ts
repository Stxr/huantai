import * as assert from 'node:assert/strict'
import * as fs from 'node:fs'
import * as os from 'node:os'
import * as path from 'node:path'
import { hostError, mockHost, mountWorker, test } from 'orca/testing'
import * as worker from './worker'

function makeTempDir(): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'huantai-orca-bridge-test-'))
}

async function postBridge(
  endpoint: string,
  token: string | null,
  body: unknown
): Promise<{ status: number; json: Record<string, unknown> }> {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' }
  if (token !== null) headers.Authorization = `Bearer ${token}`
  const response = await fetch(endpoint, {
    method: 'POST',
    headers,
    body: JSON.stringify(body)
  })
  const json = (await response.json()) as Record<string, unknown>
  return { status: response.status, json }
}

test('publishes private discovery, syncs workspaces/agents, and opens worktree & folder workspaces', async () => {
  const tempRoot = makeTempDir()
  const prevHome = process.env.HUANTAI_ORCA_HOME
  process.env.HUANTAI_ORCA_HOME = tempRoot

  const host = mockHost({
    capabilities: ['workspace:read', 'workspace:write', 'agent:read'],
    results: {
      'workspace.list': {
        workspaces: [
          {
            id: 'repo1::/tmp/demo/wt',
            kind: 'worktree',
            name: 'demo-wt',
            project: 'demo',
            path: '/tmp/demo/wt',
            branch: 'main',
            hostId: 'local'
          },
          {
            id: 'folder:abc-123',
            kind: 'folder',
            name: 'Notes Folder',
            project: null,
            path: '/tmp/notes',
            branch: null,
            hostId: 'local'
          }
        ],
        truncated: false
      },
      'agents.list': {
        agents: [
          {
            terminalId: 'term_42',
            title: 'Codex Terminal',
            agent: 'codex',
            state: 'done',
            stateStartedAt: 1795700000000,
            sessionId: '019f0000-0000-7000-8000-000000000001'
          }
        ]
      },
      'workspace.open': { opened: true },
      'terminal.focus': { focused: true },
      'statusBar.update': { ok: true }
    }
  })

  const mounted = await mountWorker(worker, {
    host,
    events: ['workspace.created', 'workspace.removed', 'workspace.changed', 'agent.status.changed'],
    commands: ['huantai.bridgeStatus']
  })

  try {
    const canonicalRoot = fs.realpathSync.native(tempRoot)
    const bridgeDir = path.join(canonicalRoot, 'huantai-bridge')
    const discoveryPath = path.join(bridgeDir, 'desktop.json')
    assert.equal(fs.statSync(bridgeDir).mode & 0o777, 0o700)
    assert.equal(fs.statSync(discoveryPath).mode & 0o777, 0o600)

    const discovery = JSON.parse(fs.readFileSync(discoveryPath, 'utf8')) as {
      protocolVersion: number
      instanceId: string
      dataDir: string
      endpoint: string
      token: string
    }
    assert.equal(discovery.protocolVersion, 1)
    assert.equal(discovery.dataDir, canonicalRoot)
    assert.match(discovery.token, /^[0-9a-f]{64}$/)

    const workspaces = JSON.parse(fs.readFileSync(path.join(bridgeDir, 'workspaces.json'), 'utf8')) as {
      workspaces: Array<{ id: string; path: string }>
    }
    assert.equal(workspaces.workspaces.length, 2)
    assert.equal(workspaces.workspaces[1].path, '/tmp/notes')

    const agents = JSON.parse(fs.readFileSync(path.join(bridgeDir, 'agents.json'), 'utf8')) as {
      agents: Array<{ terminalId: string }>
    }
    assert.equal(agents.agents.length, 1)
    assert.equal(agents.agents[0].terminalId, 'term_42')

    const readyEvent = JSON.parse(fs.readFileSync(path.join(bridgeDir, 'events.json'), 'utf8')) as {
      event: string
    }
    assert.ok(['bridge.ready', 'workspace.changed'].includes(readyEvent.event))

    await mounted.emit('agent.status.changed', {
      workspaceId: 'repo1::/tmp/demo/wt',
      paneKey: 'pane-1',
      state: 'done',
      receivedAt: Date.now(),
      sessionId: '019f0000-0000-7000-8000-000000000001'
    })
    const statusEvent = JSON.parse(fs.readFileSync(path.join(bridgeDir, 'events.json'), 'utf8')) as {
      event: string
      detail?: { state?: string }
    }
    assert.equal(statusEvent.event, 'agent.status.changed')
    assert.equal(statusEvent.detail?.state, 'done')

    // Reject missing token
    const unauth = await postBridge(discovery.endpoint, null, {})
    assert.equal(unauth.status, 401)

    // Reject instance mismatch
    const mismatch = await postBridge(discovery.endpoint, discovery.token, {
      protocolVersion: 1,
      instanceId: 'wrong-instance',
      requestId: 'req-mismatch',
      workspaceId: 'folder:abc-123',
      dataDir: canonicalRoot,
      expiresAt: Date.now() + 10_000
    })
    assert.equal(mismatch.status, 409)
    assert.equal(mismatch.json.status, 'instance-mismatch')

    // Open folder workspace via workspace.open
    const openedFolder = await postBridge(discovery.endpoint, discovery.token, {
      protocolVersion: 1,
      instanceId: discovery.instanceId,
      requestId: 'req-folder-1',
      workspaceId: 'folder:abc-123',
      sessionId: 'sess-1',
      dataDir: canonicalRoot,
      expiresAt: Date.now() + 10_000
    })
    assert.equal(openedFolder.status, 200)
    assert.equal(openedFolder.json.status, 'opened')
    assert.equal(host.callsOf('workspace.open').length, 1)
    assert.deepEqual(host.callsOf('workspace.open')[0], { workspaceId: 'folder:abc-123' })

    // Deduplicate same requestId without invoking workspace.open again
    const retryFolder = await postBridge(discovery.endpoint, discovery.token, {
      protocolVersion: 1,
      instanceId: discovery.instanceId,
      requestId: 'req-folder-1',
      workspaceId: 'folder:abc-123',
      sessionId: 'sess-1',
      dataDir: canonicalRoot,
      expiresAt: Date.now() + 10_000
    })
    assert.equal(retryFolder.status, 200)
    assert.equal(retryFolder.json.status, 'opened')
    assert.equal(host.callsOf('workspace.open').length, 1)

    // Focus terminal agent via terminal.focus
    const focusedTerm = await postBridge(discovery.endpoint, discovery.token, {
      protocolVersion: 1,
      instanceId: discovery.instanceId,
      requestId: 'req-term-1',
      workspaceId: 'repo1::/tmp/demo/wt',
      terminalId: 'term_42',
      dataDir: canonicalRoot,
      expiresAt: Date.now() + 10_000
    })
    assert.equal(focusedTerm.status, 200)
    assert.equal(focusedTerm.json.status, 'opened')
    assert.equal(host.callsOf('terminal.focus').length, 1)
    assert.deepEqual(host.callsOf('terminal.focus')[0], { terminalId: 'term_42' })

    // Map host errors cleanly
    host.respond('workspace.open', () => {
      throw hostError('action_failed', 'workspace not found')
    })
    const missingWs = await postBridge(discovery.endpoint, discovery.token, {
      protocolVersion: 1,
      instanceId: discovery.instanceId,
      requestId: 'req-missing',
      workspaceId: 'folder:gone',
      dataDir: canonicalRoot,
      expiresAt: Date.now() + 10_000
    })
    assert.equal(missingWs.status, 200)
    assert.equal(missingWs.json.status, 'not-found')

    const statusText = await mounted.command('huantai.bridgeStatus')
    assert.equal(typeof statusText, 'string')
    assert.ok(String(statusText).includes('Huantai Bridge ready'))
  } finally {
    await mounted.deactivate()
    const canonicalRoot = fs.realpathSync.native(tempRoot)
    assert.equal(fs.existsSync(path.join(canonicalRoot, 'huantai-bridge', 'desktop.json')), false)
    fs.rmSync(tempRoot, { recursive: true, force: true })
    if (prevHome === undefined) delete process.env.HUANTAI_ORCA_HOME
    else process.env.HUANTAI_ORCA_HOME = prevHome
  }
})
