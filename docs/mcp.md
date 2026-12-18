# Model Context Protocol

Lunar's headless host serves extension tools to MCP clients over stdio or
Streamable HTTP in JSON response mode (no SSE or persistent sessions). Tools are
read-only by default: write tools are registered but hidden and uncallable unless
the operator names the callers allowed to use them with `--mcp-write NAME,...`.

## Write a tool

Declare `"mcp"` in the manifest's `capabilities`, and include `"headless"` in
`modes` (schema version 2, host API 5). For example:

```json
{"schema_version":2,"id":"example-tool","name":"Example Tool","version":"1.0",
 "host_api":5,"modes":["headless"],"capabilities":["mcp"]}
```

Register tools from `register`, naming the extension as their owner (as with `ctx:addRoute`):

```lua
local M = {}
function M:register(ctx)
    self.tool = assert(ctx:addTool({
        name = "releases",
        description = "List available releases",
        input_schema = {
            type = "object",
            properties = { project = { type = "string" } },
            required = { "project" },
        },
        access = "read",
        handler = function(args, call)
            return { project = args.project, caller = call.caller }
        end,
    }, self))
end
return M
```

`ctx:addTool(spec, owner)` returns a handle or `nil, error`; `owner` is the
extension (`self` in `register`). `ctx:removeTool(handle, owner)` removes it;
unloading automatically removes all owned tools. Extension subclasses can also use
`self:addTool(spec)` and `self:removeTool(handle)`.
Tool names use `[A-Za-z0-9_-]`, are 1–48 characters, and are exposed as
`<manifest id>_<name>` (at most 64 characters); duplicates are rejected.
`description` and `handler` are required. `input_schema` defaults to
`{type="object", properties={}}`; `access` defaults to `"read"` and can be
`"write"`. Required top-level properties and their JSON types are checked before
invocation. Extensions must validate deeper schema constraints themselves.

A handler returns a string or Lua table synchronously. Tables appear both as JSON
in a text content block and as `structuredContent`. For asynchronous work, return
nothing and later invoke `call.done(result)` or `call.fail(message)`, for example
from a timer, HTTP callback, or job completion. The default timeout is 120 seconds
and produces `isError=true` with `"timed out"`. Completion is accepted only once.
Lua errors become a generic tool error without a traceback; `call.fail` messages
are client-visible, so never include credentials. `call.caller` is the bearer
token's configured name on HTTP and `"stdio"` on stdio.

`ctx:mcpTransport()` returns `"stdio"`, `"http"`, or `nil`. An extension can skip
background schedulers when the process exists only to serve stdio MCP.

## Stdio

```text
lunar-cli --headless --dev --extensions /path/to/extensions --mcp-stdio
```

Messages are newline-delimited JSON-RPC 2.0. Stdin is polled without blocking the
event loop on Windows pipes and POSIX. EOF stops the host after pending calls
finish. Stdout carries protocol messages; logs and ordinary extension prints go
to stderr. Extensions must not explicitly write diagnostics to `io.stdout`.
`--until-idle` does not exit while stdin remains open.

A Claude Code project `.mcp.json` (use an absolute executable path):

```json
{"mcpServers":{"lunar":{"type":"stdio","command":"/opt/lunar/lunar-cli",
 "args":["--headless","--pack","my-org","--mcp-stdio"]}}}
```

Or register it using the CLI:

```sh
claude mcp add --transport stdio lunar -- /opt/lunar/lunar-cli --headless --pack my-org --mcp-stdio
```

On Windows use `C:/path/to/lunar-cli.exe` for the command.

## HTTP

```text
lunar-cli --headless --listen 127.0.0.1:8470 --tokens-file /secure/lunar.tokens --mcp
```

POST `/mcp` uses the existing host's bearer authentication and TLS restrictions.
GET and DELETE return 405. Notifications return 202 without a body; requests
return 200 `application/json`, including asynchronous tool results. An `Origin`
header, when present, must exactly match the configured listener's scheme, host
and explicit port, such as `http://127.0.0.1:8470`. No Origin header is required
for non-browser clients. Reverse proxies must preserve that policy; arbitrary
browser origins and forwarded host headers are not trusted.

```json
{"mcpServers":{"lunar":{"type":"http","url":"http://127.0.0.1:8470/mcp",
 "headers":{"Authorization":"Bearer ${LUNAR_MCP_TOKEN}"}}}}
```

```sh
claude mcp add --transport http lunar http://127.0.0.1:8470/mcp --header "Authorization: Bearer $LUNAR_MCP_TOKEN"
```

Keep tokens out of source control and shell history. The token file contains one
`name token` pair per line; see [Headless host](headless.md) for permissions and
TLS setup. Non-loopback listeners require a TLS certificate and key.

## Protocol and security

Lunar prefers protocol version `2025-06-18` and also accepts `2025-03-26` and
`2024-11-05`. It supports `initialize`, `notifications/initialized`, `ping`,
`tools/list`, and `tools/call`; batches are rejected. Lists are not paginated and
`listChanged` is false. No prompts, resources, or server-initiated messages are
advertised.

Every tool call is logged at INFO with tool name, caller, duration in seconds,
and ok/error outcome. Arguments and returned values are never logged by MCP.
Capabilities are correctness checks, not a sandbox: install only trusted
extensions. A read tool can still leak sensitive data if the extension returns
it. Grant tokens only to trusted clients and audit extension output. Enabling
`--mcp-write NAME,...` lists the callers that may see and call write tools: the
names of bearer tokens in the tokens file (HTTP), or `stdio`. Every other caller
sees read tools only. A named caller may use every registered write tool; there is
no per-tool authorization in this phase, so name only callers you would trust with
all of them.
