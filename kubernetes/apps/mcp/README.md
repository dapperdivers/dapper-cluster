# MCP tool servers

In-cluster MCP servers that agents call for tools. They sit in their own namespace so they
do not depend on any one agent platform. Round Table knights are the callers today.

| Folder          | Service                     | Tools                                                                                    |
| --------------- | --------------------------- | ---------------------------------------------------------------------------------------- |
| `cve-mcp/`      | `cve-mcp.mcp.svc:8000`      | CVE lookups: NVD severity, CISA known-exploited status, EPSS score, recent KEV additions |
| `deals-mcp/`    | `deals-mcp.mcp.svc:8000`    | Hardware prices: eBay Browse and GSA Auctions searches                                   |
| `weather-mcp/`  | `weather-mcp.mcp.svc:8000`  | US forecast, weather alerts and tonight's sky for a point                                |
| `web-browser/`  | `web-browser.mcp.svc:8000`  | A public web page read in a real browser (for pages `web-fetch` cannot read)             |
| `web-fetch/`    | `web-fetch.mcp.svc:8000`    | A public web page as Markdown                                                            |
| `web-search/`   | `web-search.mcp.svc:8000`   | Web search through the cluster SearXNG                                                   |
| `miniflux-mcp/` | `miniflux-mcp.mcp.svc:8080` | The owner's Miniflux feed reader                                                         |

The first five run from one image, `ghcr.io/dapperdivers/mcp-servers` (code in
`dapperdivers/mcp-servers`; the container argument picks the server). They serve public
data only, reach nothing on the LAN, and share one bearer token, `MCP_SERVERS_TOKEN` in Infisical. Four of them reach the public internet on 443 and nothing
in the cluster; `web-search` is the exception: it reaches the SearXNG pods in `selfhosted`
on 8080 and has no internet access. `miniflux-mcp` holds the owner's
reader key, reaches Miniflux only, and has its own token, `MINIFLUX_MCP_TOKEN`.

## Who may call them

Each server's `ciliumnetworkpolicy.yaml` admits Round Table knight pods and nothing else.
The bearer token is checked on every `/mcp` request.

A caller keeps its own copy of the `Authorization` header, read from the same Infisical
key: `roundtable/knights/app/mcp-auth.yaml` for knights.

To give a knight one of these servers, list it on the knight under `spec.mcpServers` and
`spec.egress.allowedServices` (namespace `mcp`, the pod port from the table).
