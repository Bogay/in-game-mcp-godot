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

## resources/read or resources/subscribe for a URI that does not exist (2025-11-25 and
## earlier). Requests on protocol 2026-07-28 get INVALID_PARAMS with data.uri instead.
const RESOURCE_NOT_FOUND := -32002

# --- MCP 2026-07-28 (all sent with HTTP 400 on Streamable HTTP) ---

## Mcp-Method, Mcp-Name, Mcp-Param-* or MCP-Protocol-Version headers are missing or
## do not match the request body.
const HEADER_MISMATCH := -32020
## The request needs a client capability it did not declare in _meta.
## error.data.requiredCapabilities is a ClientCapabilities object, e.g. { "sampling": {} }.
const MISSING_REQUIRED_CLIENT_CAPABILITY := -32021
## The protocol version in the request is not one this server speaks.
## error.data has "supported" (Array) and "requested".
const UNSUPPORTED_PROTOCOL_VERSION := -32022

# --- General-purpose codes from the Events extension (SEP-3415) ---

## A referenced entity does not exist, e.g. an unknown event name (data.kind = "event").
const NOT_FOUND := -32023
## The caller may not use this entity with these arguments.
const FORBIDDEN := -32024
## A server limit was reached; data.limit names it (e.g. "streams").
const RESOURCE_EXHAUSTED := -32025
## Well-formed, but this option is not offered here, e.g. webhook delivery
## (data = { "feature": "deliveryMode", "value": "webhook" }).
const UNSUPPORTED := -32026

# --- Server-defined (-32000 to -32099), same values as the official TypeScript SDK ---

## A request arrived before the initialize handshake finished.
const SERVER_NOT_INITIALIZED := -32000
## A server->client request ended because its session closed or the server stopped.
const CONNECTION_CLOSED := -32000
## A server->client request got no answer in time (the client is sent notifications/cancelled).
const REQUEST_TIMEOUT := -32001
