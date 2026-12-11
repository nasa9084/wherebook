import { WebStandardStreamableHTTPServerTransport } from "@modelcontextprotocol/sdk/server/webStandardStreamableHttp.js";
import type { LocationRepository } from "./repository";
import { createMcpServer, type ToolOptions } from "./tools";

/**
 * Answer one MCP request (Streamable HTTP, stateless: a fresh server per request, JSON responses).
 * Works the same on Node and on Workers
 */
export async function handleMcpRequest(
  request: Request,
  repository: LocationRepository,
  options: ToolOptions,
): Promise<Response> {
  if (request.method !== "POST") {
    // Stateless: no server-initiated stream (GET) and no sessions to end (DELETE)
    return new Response(JSON.stringify({ jsonrpc: "2.0", error: { code: -32000, message: "Method not allowed" }, id: null }), {
      status: 405,
      headers: { Allow: "POST", "Content-Type": "application/json" },
    });
  }
  const server = createMcpServer(repository, options);
  const transport = new WebStandardStreamableHTTPServerTransport({ sessionIdGenerator: undefined, enableJsonResponse: true });
  await server.connect(transport);
  try {
    return await transport.handleRequest(request);
  } finally {
    // The JSON response is complete once returned
    void server.close();
  }
}
