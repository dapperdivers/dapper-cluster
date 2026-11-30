# MCP tool servers

In-cluster MCP servers that agents call for tools. They sit in their own namespace so they
do not depend on any one agent platform: Round Table knights use them today, and kagent
agents do while kagent is still installed.

| Folder          | Service                     | Tools                                                                                    |
| --------------- | --------------------------- | ---------------------------------------------------------------------------------------- |
| `cve-mcp/`      | `cve-mcp.mcp.svc:8000`      | CVE lookups: NVD severity, CISA known-exploited status, EPSS score, recent KEV additions |
| `deals-mcp/`    | `deals-mcp.mcp.svc:8000`    | Hardware prices: eBay Browse and GSA Auctions searches                                   |
| `weather-mcp/`  | `weather-mcp.mcp.svc:8000`  | US forecast, weather alerts and tonight's sky for a point                                |
| `web-fetch/`    | `web-fetch.mcp.svc:8000`    | A public web page as Markdown                                                            |
| `miniflux-mcp/` | `miniflux-mcp.mcp.svc:8080` | The owner's Miniflux feed reader                                                         |

The first four run from one image, `ghcr.io/dapperdivers/mcp-servers` (code in
`dapperdivers/mcp-servers`; the container argument picks the server). They serve public
data only, reach the public internet on 443 and nothing in the cluster or on the LAN, and
share one bearer token, `MCP_SERVERS_TOKEN` in Infisical. `miniflux-mcp` holds the owner's
reader key, reaches Miniflux only, and has its own token, `MINIFLUX_MCP_TOKEN`.

The vault tool server is not here: it lives beside the vault, in `selfhosted/vault-mcp/`.

## Who may call them

Each server's `ciliumnetworkpolicy.yaml` admits Round Table knight pods, the kagent
controller and Agent Substrate's egress gateway. The bearer token is checked on every
`/mcp` request.

A caller keeps its own copy of the `Authorization` header, read from the same Infisical
key: `roundtable/knights/app/mcp-auth.yaml` for knights, and
`kagent/kagent/agents/platform/mcp-auth.yaml` for kagent's `RemoteMCPServer` objects.

To give a knight one of these servers, list it on the knight under `spec.mcpServers` and
`spec.egress.allowedServices` (namespace `mcp`, the pod port from the table).
