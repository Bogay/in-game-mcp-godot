extends RefCounted
class_name MCPErrorCode

## JSON-RPC error codes used by the MCP server.
## Game code can compare against them, e.g. after MCPServer.send_client_request():
##     if response.get("error", {}).get("code") == MCPErrorCode.REQUEST_TIMEOUT: ...
## Core scripts preload this file instead of using the class name, so they work
## before the editor has rebuilt its global class cache.

# --- JSON-RPC 2.0 ---

## The message is not valid JSON.
const PARSE_ERROR := -32700
## Valid JSON, but not a valid request (wrong jsonrpc version, batch on 2025-06-18+).
const INVALID_REQUEST := -32600
## Unknown method, or a task request the tool does not allow (and the reverse).
const METHOD_NOT_FOUND := -32601
## Bad or missing parameters, unknown tool, unknown task, invalid cursor.
const INVALID_PARAMS := -32602
## Unexpected failure inside the server.
const INTERNAL_ERROR := -32603

# --- MCP spec ---

## resources/read or resources/subscribe for a URI that does not exist.
const RESOURCE_NOT_FOUND := -32002

# --- Server-defined (-32000 to -32099), same values as the official TypeScript SDK ---

## A request arrived before the initialize handshake finished.
const SERVER_NOT_INITIALIZED := -32000
## A server->client request ended because its session closed or the server stopped.
const CONNECTION_CLOSED := -32000
## A server->client request got no answer in time (the client is sent notifications/cancelled).
const REQUEST_TIMEOUT := -32001
