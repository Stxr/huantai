import * as crypto from 'node:crypto'
import * as fs from 'node:fs'
import * as http from 'node:http'
import * as os from 'node:os'
import * as path from 'node:path'
import type { OrcaWorkerApi } from 'orca/worker'

const ROUTE_PATH = '/huantai/orca-bridge/v1/open'
const MAX_BODY_BYTES = 32 * 1024
const MAX_WORKSPACE_AGENTS_SCAN = 64

type BridgeStatus =
  | 'opened'
  | 'not-found'
  | 'unsupported-target'
  | 'action-failed'
  | 'unavailable'
  | 'instance-mismatch'
  | 'invalid-request'

interface BridgeResponse {
  protocolVersion: 1
  requestId: string
  workspaceId: string
  sessionId?: string
  status: BridgeStatus
}

interface BridgeState {
  instanceId: string
  dataDir: string
  bridgeDir: string
  discoveryPath: string
  endpoint: string
  token: string
  server: http.Server
  syncTimer: ReturnType<typeof setTimeout> | null
  workspaceCount: number
  terminalAgentCount: number
  recentResults: Map<string, { statusCode: number; body: BridgeResponse }>
}

let activeState: BridgeState | null = null

function resolveDataDir(): string {
  const configured = process.env.HUANTAI_ORCA_HOME?.trim()
  const raw = configured
    ? configured.startsWith('~/')
      ? path.join(os.homedir(), configured.slice(2))
      : configured
    : path.join(os.homedir(), 'Library', 'Application Support', 'orca')
  try {
    return fs.realpathSync.native(raw)
  } catch {
    return path.resolve(raw)
  }
}

function ensureBridgeDir(dataDir: string): string {
  const bridgeDir = path.join(dataDir, 'huantai-bridge')
  fs.mkdirSync(dataDir, { recursive: true })
  if (fs.existsSync(bridgeDir)) {
    const stat = fs.lstatSync(bridgeDir)
    if (stat.isSymbolicLink() || !stat.isDirectory()) {
      throw new Error('huantai-bridge path must be a regular directory')
    }
    fs.chmodSync(bridgeDir, 0o700)
  } else {
    fs.mkdirSync(bridgeDir, { mode: 0o700 })
    fs.chmodSync(bridgeDir, 0o700)
  }
  return bridgeDir
}

function writeAtomicPrivateJSON(dir: string, filename: string, payload: unknown): void {
  const target = path.join(dir, filename)
  const temp = path.join(dir, `.${filename}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`)
  const content = JSON.stringify(payload)
  fs.writeFileSync(temp, content, { mode: 0o600 })
  fs.chmodSync(temp, 0o600)
  fs.renameSync(temp, target)
}

function constantTimeBearerMatch(header: string | undefined, expectedToken: string): boolean {
  if (!header || !header.startsWith('Bearer ')) return false
  const received = header.slice('Bearer '.length)
  const a = Buffer.from(received, 'utf8')
  const b = Buffer.from(expectedToken, 'utf8')
  if (a.length !== b.length) return false
  return crypto.timingSafeEqual(a, b)
}

function sendJSON(res: http.ServerResponse, statusCode: number, body: unknown): void {
  const encoded = Buffer.from(JSON.stringify(body), 'utf8')
  res.writeHead(statusCode, {
    'Content-Type': 'application/json; charset=utf-8',
    'Content-Length': String(encoded.length),
    'Cache-Control': 'no-store'
  })
  res.end(encoded)
}

function readBoundedBody(req: http.IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = []
    let total = 0
    req.on('data', (chunk: Buffer) => {
      total += chunk.length
      if (total > MAX_BODY_BYTES) {
        req.destroy()
        reject(new Error('body_too_large'))
        return
      }
      chunks.push(chunk)
    })
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')))
    req.on('error', reject)
  })
}

function mapHostError(error: unknown): BridgeStatus {
  const err = error as { code?: string; message?: string } | null
  const code = err?.code ?? ''
  const message = (err?.message ?? '').toLowerCase()
  if (code === 'not_permitted' || code === 'capability_denied') return 'unsupported-target'
  if (code === 'unavailable') return 'unavailable'
  if (code === 'invalid_params') return 'invalid-request'
  if (message.includes('not found') || message.includes('unknown') || message.includes('no workspace')) {
    return 'not-found'
  }
  return 'action-failed'
}

async function syncMetadata(orca: OrcaWorkerApi, state: BridgeState): Promise<void> {
  try {
    const listed = await orca.host.call('workspace.list', { includeStatus: false })
    const workspaces = listed.workspaces.map((ws) => ({
      id: ws.id,
      kind: ws.kind,
      name: ws.name,
      project: ws.project ?? null,
      path: ws.path,
      branch: ws.branch ?? null,
      hostId: ws.hostId ?? null
    }))
    state.workspaceCount = workspaces.length
    writeAtomicPrivateJSON(state.bridgeDir, 'workspaces.json', {
      updatedAt: Date.now(),
      workspaces
    })

    const localWorkspaces = workspaces
      .filter((ws) => ws.hostId === 'local' || ws.hostId === null)
      .slice(0, MAX_WORKSPACE_AGENTS_SCAN)

    const terminalAgents: Array<{
      workspaceId: string
      terminalId: string
      title: string | null
      agent: string | null
      state: string
      stateStartedAt: number
      sessionId: string | null
    }> = []

    if (orca.host.has('agents.list')) {
      const seenTerminals = new Set<string>()
      for (const ws of localWorkspaces) {
        try {
          const result = await orca.host.call('agents.list', { workspaceId: ws.id })
          for (const agent of result.agents) {
            if (!agent.terminalId || seenTerminals.has(agent.terminalId)) continue
            seenTerminals.add(agent.terminalId)
            terminalAgents.push({
              workspaceId: ws.id,
              terminalId: agent.terminalId,
              title: agent.title ?? null,
              agent: agent.agent ?? null,
              state: agent.state,
              stateStartedAt: agent.stateStartedAt,
              sessionId: agent.sessionId ?? null
            })
          }
        } catch {
          // Ignore individual workspace read failures (e.g. removed mid-scan).
        }
      }
    }

    state.terminalAgentCount = terminalAgents.length
    writeAtomicPrivateJSON(state.bridgeDir, 'agents.json', {
      updatedAt: Date.now(),
      agents: terminalAgents
    })
  } catch (error) {
    orca.log(`metadata sync skipped: ${error instanceof Error ? error.message : String(error)}`)
  }
}

function publishEventSignal(state: BridgeState, event: string, detail?: Record<string, unknown>): void {
  try {
    writeAtomicPrivateJSON(state.bridgeDir, 'events.json', {
      event,
      at: Date.now(),
      ...(detail ? { detail } : {})
    })
  } catch {
    // Non-fatal wakeup hint.
  }
}

function scheduleSync(
  orca: OrcaWorkerApi,
  state: BridgeState,
  event: string,
  detail?: Record<string, unknown>
): void {
  publishEventSignal(state, event, detail)
  if (state.syncTimer) clearTimeout(state.syncTimer)
  state.syncTimer = setTimeout(() => {
    state.syncTimer = null
    if (activeState === state) {
      void syncMetadata(orca, state)
    }
  }, 250)
}

function rememberResult(
  state: BridgeState,
  requestId: string,
  entry: { statusCode: number; body: BridgeResponse }
): void {
  state.recentResults.set(requestId, entry)
  if (state.recentResults.size > 64) {
    const oldest = state.recentResults.keys().next().value
    if (oldest) state.recentResults.delete(oldest)
  }
}

async function handleOpenRequest(
  orca: OrcaWorkerApi,
  state: BridgeState,
  req: http.IncomingMessage,
  res: http.ServerResponse
): Promise<void> {
  if (req.method !== 'POST' || req.url !== ROUTE_PATH) {
    sendJSON(res, 404, { error: 'not_found' })
    return
  }
  if (!constantTimeBearerMatch(req.headers.authorization, state.token)) {
    sendJSON(res, 401, { error: 'unauthorized' })
    return
  }

  let rawBody: string
  try {
    rawBody = await readBoundedBody(req)
  } catch (error) {
    const status = error instanceof Error && error.message === 'body_too_large' ? 413 : 400
    sendJSON(res, status, { error: 'invalid_body' })
    return
  }

  let payload: Record<string, unknown>
  try {
    const parsed = JSON.parse(rawBody)
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      throw new Error('not_object')
    }
    payload = parsed as Record<string, unknown>
  } catch {
    sendJSON(res, 400, {
      protocolVersion: 1,
      requestId: '',
      workspaceId: '',
      status: 'invalid-request'
    })
    return
  }

  const requestId = typeof payload.requestId === 'string' ? payload.requestId : ''
  const workspaceId = typeof payload.workspaceId === 'string' ? payload.workspaceId : ''
  const sessionId = typeof payload.sessionId === 'string' ? payload.sessionId : undefined
  const terminalId = typeof payload.terminalId === 'string' ? payload.terminalId : undefined
  const instanceId = typeof payload.instanceId === 'string' ? payload.instanceId : ''
  const dataDir = typeof payload.dataDir === 'string' ? payload.dataDir : ''
  const expiresAt = typeof payload.expiresAt === 'number' ? payload.expiresAt : 0

  if (
    payload.protocolVersion !== 1 ||
    !requestId ||
    requestId.length > 128 ||
    !workspaceId ||
    workspaceId.length > 1024 ||
    dataDir !== state.dataDir ||
    !Number.isFinite(expiresAt) ||
    expiresAt <= Date.now()
  ) {
    sendJSON(res, 400, {
      protocolVersion: 1,
      requestId,
      workspaceId,
      ...(sessionId ? { sessionId } : {}),
      status: 'invalid-request'
    } satisfies BridgeResponse)
    return
  }

  if (instanceId !== state.instanceId) {
    sendJSON(res, 409, {
      protocolVersion: 1,
      requestId,
      workspaceId,
      ...(sessionId ? { sessionId } : {}),
      status: 'instance-mismatch'
    } satisfies BridgeResponse)
    return
  }

  const cached = state.recentResults.get(requestId)
  if (cached) {
    sendJSON(res, cached.statusCode, cached.body)
    return
  }

  let status: BridgeStatus = 'opened'
  try {
    if (terminalId && orca.host.has('terminal.focus')) {
      const focused = await orca.host.call('terminal.focus', { terminalId })
      if (!focused.focused) {
        await orca.host.call('workspace.open', { workspaceId })
      }
    } else {
      await orca.host.call('workspace.open', { workspaceId })
    }
  } catch (error) {
    status = mapHostError(error)
    orca.log(`open failed (${workspaceId}): ${error instanceof Error ? error.message : String(error)}`)
  }

  const response: BridgeResponse = {
    protocolVersion: 1,
    requestId,
    workspaceId,
    ...(sessionId ? { sessionId } : {}),
    status
  }
  rememberResult(state, requestId, { statusCode: 200, body: response })
  sendJSON(res, 200, response)
}

export default async function activate(orca: OrcaWorkerApi): Promise<void> {
  if (activeState) {
    await deactivate()
  }

  const dataDir = resolveDataDir()
  const bridgeDir = ensureBridgeDir(dataDir)
  const instanceId = crypto.randomUUID()
  const token = crypto.randomBytes(32).toString('hex')
  const discoveryPath = path.join(bridgeDir, 'desktop.json')

  const state: BridgeState = {
    instanceId,
    dataDir,
    bridgeDir,
    discoveryPath,
    endpoint: '',
    token,
    server: null as unknown as http.Server,
    syncTimer: null,
    workspaceCount: 0,
    terminalAgentCount: 0,
    recentResults: new Map()
  }

  const server = http.createServer((req, res) => {
    void handleOpenRequest(orca, state, req, res)
  })
  state.server = server

  await new Promise<void>((resolve, reject) => {
    server.once('error', reject)
    server.listen(0, '127.0.0.1', () => {
      server.removeListener('error', reject)
      resolve()
    })
  })

  const address = server.address()
  if (!address || typeof address === 'string') {
    server.close()
    throw new Error('Failed to bind loopback bridge port')
  }

  state.endpoint = `http://127.0.0.1:${address.port}${ROUTE_PATH}`
  activeState = state

  writeAtomicPrivateJSON(bridgeDir, 'desktop.json', {
    protocolVersion: 1,
    instanceId,
    pid: process.pid,
    dataDir,
    endpoint: state.endpoint,
    token,
    startedAt: Date.now()
  })

  if (orca.host.has('statusBar.update')) {
    try {
      await orca.host.call('statusBar.update', {
        id: 'bridge-status',
        text: '换台',
        icon: 'link',
        tone: 'success',
        tooltip: `换台 Orca 桥接已就绪 (${address.port})`
      })
    } catch {
      // Headless runtimes have no desktop status bar.
    }
  }

  await syncMetadata(orca, state)
  publishEventSignal(state, 'bridge.ready')

  orca.events.on('workspace.created', (payload) =>
    scheduleSync(orca, state, 'workspace.created', { workspaceId: payload.workspaceId })
  )
  orca.events.on('workspace.removed', (payload) =>
    scheduleSync(orca, state, 'workspace.removed', { workspaceId: payload.workspaceId })
  )
  orca.events.on('workspace.changed', (payload) =>
    scheduleSync(orca, state, 'workspace.changed', {
      workspaceId: payload.context?.workspaceId ?? null
    })
  )
  orca.events.on('agent.status.changed', (payload) =>
    scheduleSync(orca, state, 'agent.status.changed', {
      workspaceId: payload.workspaceId,
      sessionId: payload.sessionId ?? null,
      state: payload.state
    })
  )

  orca.commands.register('huantai.bridgeStatus', async () => {
    await syncMetadata(orca, state)
    return `Huantai Bridge ready on ${state.endpoint} · ${state.workspaceCount} workspaces · ${state.terminalAgentCount} terminal agents`
  })

  orca.log(`Huantai bridge listening on ${state.endpoint}`)
}

export async function deactivate(): Promise<void> {
  const state = activeState
  activeState = null
  if (!state) return

  if (state.syncTimer) {
    clearTimeout(state.syncTimer)
    state.syncTimer = null
  }

  await new Promise<void>((resolve) => {
    state.server.close(() => resolve())
  })

  try {
    const raw = fs.readFileSync(state.discoveryPath, 'utf8')
    const parsed = JSON.parse(raw) as { instanceId?: string }
    if (parsed.instanceId === state.instanceId) {
      fs.unlinkSync(state.discoveryPath)
    }
  } catch {
    // Already removed or replaced by a newer instance.
  }
}
