#!/usr/bin/env zx
// One task = one git worktree = one box. See SKILL.md for the workflow.

$.verbose = false

const BOX = `${os.homedir()}/.local/bin/box`
const CODE = '/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code'
const BRANCH_PREFIX = 'ryan953/'

const USAGE = `box-task <command> [name] [options]

commands
  up [name]      worktree + box + sync + VS Code + devserver (default)
  sync [name]    send the worktree to its box again
  back [name]    bring the box's commits and edits into the worktree
  code [name]    open VS Code on the box at the synced checkout
  serve [name]   start the devserver and print its link
  status [name]  show the mapping and the box's state
  rm [name]      delete the box (asks first); --worktree also removes the worktree

name defaults to the worktree you are in (<repo>/.claude/worktrees/<name>).

options
  --repo <path>   main checkout (default: the repo of the current folder)
  --base <ref>    start point for a new worktree (default: origin/master)
  --no-code       skip VS Code
  --no-serve      skip the devserver
  --json          print the result as JSON (for agents)`

const [cmd = 'up', nameArg] = argv._

async function resolveRepo() {
  const from = argv.repo ? path.resolve(argv.repo) : process.cwd()
  const common = (
    await $({cwd: from})`git rev-parse --path-format=absolute --git-common-dir`
  ).stdout.trim()
  return path.dirname(common)
}

function nameFromCwd(repo) {
  const prefix = path.join(repo, '.claude/worktrees') + path.sep
  const cwd = process.cwd()
  if (!cwd.startsWith(prefix)) return null
  return cwd.slice(prefix.length).split(path.sep)[0]
}

// Box names show up in hostnames and URLs (8000--<name>.box.getsentry.net),
// so keep them DNS-safe.
function boxNameFor(name) {
  return name
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40)
}

async function task() {
  const repo = await resolveRepo()
  const name = nameArg ?? nameFromCwd(repo)
  if (!name) {
    echo(USAGE)
    throw new Error('Give a name, or run this inside <repo>/.claude/worktrees/<name>.')
  }
  const box = boxNameFor(name)
  return {
    name,
    repo,
    worktree: path.join(repo, '.claude/worktrees', name),
    box,
    sshHost: `box-${box}`,
    // box sync puts a checkout at /workspace/<repo>, the same for sentry and
    // getsentry, so one box can hold a task that spans both.
    remotePath: `/workspace/${path.basename(repo)}`,
  }
}

// The repo's post-checkout hook runs a full local devenv sync (venv, node,
// devservices). The box has its own environment, so skip hooks here.
const NO_HOOKS = ['-c', 'core.hooksPath=/dev/null']

async function ensureWorktree(t) {
  if (await fs.pathExists(t.worktree)) return 'reused'
  const branch = BRANCH_PREFIX + t.name
  const exists =
    (await $({cwd: t.repo, nothrow: true})`git rev-parse --verify --quiet refs/heads/${branch}`)
      .exitCode === 0
  if (exists) {
    await $({cwd: t.repo})`git ${NO_HOOKS} worktree add ${t.worktree} ${branch}`
  } else {
    const base = argv.base ?? 'origin/master'
    if (base.startsWith('origin/')) {
      // Explicit refspec: the clone may fetch only master by default, which
      // would leave origin/<branch> missing for a PR branch.
      const b = base.slice('origin/'.length)
      await $({cwd: t.repo})`git fetch origin ${`+refs/heads/${b}:refs/remotes/origin/${b}`}`
    }
    await $({cwd: t.repo})`git ${NO_HOOKS} worktree add -b ${branch} ${t.worktree} ${base}`
  }
  return 'created'
}

async function boxInfo(box) {
  const list = JSON.parse((await $`${BOX} list --json`).stdout)
  return list.find(b => b.name === box) ?? null
}

async function ensureBox(t) {
  const info = await boxInfo(t.box)
  if (!info) {
    await $`${BOX} create ${t.box} --json`
    return 'created'
  }
  if (info.status !== 'running') {
    await $`${BOX} wake ${t.box}`
    return 'woken'
  }
  return 'running'
}

async function sync(t, back = false) {
  const args = back ? ['--back'] : []
  const out = await $({cwd: t.worktree})`${BOX} sync ${t.box} ${args}`
  return (out.stdout + out.stderr).trim()
}

async function openCode(t) {
  const target = `ssh-remote+${t.sshHost}`
  if (await fs.pathExists(CODE)) {
    await $`${CODE} --new-window --remote ${target} ${t.remotePath}`
  } else {
    await $`open ${`vscode://vscode-remote/${target}${t.remotePath}`}`
  }
}

async function serve(t) {
  const out = await $`${BOX} serve ${t.box}`
  const text = out.stdout + out.stderr
  const urls = [...new Set(text.match(/https:\/\/[^\s)]+/g) ?? [])]
  return {urls, output: text.trim()}
}

function report(result) {
  if (argv.json) {
    echo(JSON.stringify(result, null, 2))
    return
  }
  for (const [k, v] of Object.entries(result)) {
    echo(`${k.padEnd(10)} ${Array.isArray(v) ? v.join('\n           ') : v}`)
  }
}

if (argv.help || argv.h) {
  echo(USAGE)
  process.exit(0)
}

const t = await task()

switch (cmd) {
  case 'up': {
    const worktree = await ensureWorktree(t)
    const box = await ensureBox(t)
    const synced = await sync(t)
    if (argv.code !== false) await openCode(t)
    const served = argv.serve === false ? null : await serve(t)
    report({
      ...t,
      worktreeState: worktree,
      boxState: box,
      sync: synced,
      urls: served?.urls ?? [],
    })
    break
  }
  case 'sync':
    report({box: t.box, sync: await sync(t)})
    break
  case 'back':
    report({box: t.box, sync: await sync(t, true)})
    break
  case 'code':
    await openCode(t)
    report({sshHost: t.sshHost, remotePath: t.remotePath})
    break
  case 'serve': {
    const served = await serve(t)
    report({box: t.box, urls: served.urls})
    break
  }
  case 'status':
    report({...t, status: (await boxInfo(t.box))?.status ?? 'none'})
    break
  case 'rm': {
    const answer = await question(`Delete box ${t.box} and all its files? [y/N] `)
    if (answer.trim().toLowerCase() !== 'y') break
    await $`${BOX} kill ${t.box} -y`
    if (argv.worktree) await $({cwd: t.repo})`git worktree remove ${t.worktree}`
    report({removed: t.box, worktree: argv.worktree ? t.worktree : 'kept'})
    break
  }
  default:
    echo(USAGE)
    process.exitCode = 1
}
