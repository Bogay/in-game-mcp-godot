# 疑難排解

先執行檢查腳本，多數問題會在這裡找到原因：

```bash
./workshop/precheck.sh            # 遊戲啟動前
./workshop/precheck.sh --server   # 遊戲啟動後
```

MCP 伺服器預設位址：`http://127.0.0.1:9090/sse`

---

## 1. 找不到 Godot / 版本太舊

**症狀：** `[FAIL] Godot not found` 或 `Godot version is ...`

**解法：**
- 需要 Godot **4.6 或更新版本**（標準版即可，不需要 .NET 版；只有 Level 3 的 C# 練習才需要 .NET 版）。
- 把 `godot` 放進 `PATH`，或放在專案資料夾的 `bin/godot`。
- 也可以直接用 Godot 編輯器開啟專案資料夾，按 F5 執行。

## 2. 連接埠 9090 已被占用

**症狀：** `[FAIL] Port 9090 is already in use`

**解法：**
- 關掉先前開啟的 Godot 遊戲視窗（常見原因）。
- 或改用其他連接埠，啟動時加上參數：

  ```bash
  godot --path . --mcp-port=9191
  ```

  之後客戶端的網址也要改成 `http://127.0.0.1:9191/sse`。
- 也可以用環境變數：`MCP_PORT=9191`。

## 3. 檢查腳本通過，但客戶端連不上

依序確認：

1. **遊戲有在執行嗎？** 伺服器只在遊戲執行時開啟。先跑 `./workshop/precheck.sh --server`。
2. **網址有寫對嗎？** 要用 `http://127.0.0.1:9090/sse`，路徑結尾是 `/sse`。
3. **傳輸類型選對了嗎？** 客戶端要選 HTTP（Streamable HTTP）或 SSE，不要選 stdio 或 WebSocket。
4. **主機名稱被擋？** 伺服器預設只接受 `localhost`、`127.0.0.1`、`[::1]`。如果你用別的主機名稱（例如區網 IP），要加上 `--mcp-allowed-hosts=...`。
5. **有防火牆或 VPN 嗎？** 暫時關閉再試一次。

### Claude Code

```bash
claude mcp add --transport http godot-mcp http://127.0.0.1:9090/sse
claude mcp list
```

### VS Code Copilot / Antigravity

請看對應的客戶端說明頁（`workshop/clients/`，之後補上）。

## 4. 客戶端連上了，但看不到工具

- 確認遊戲已完全載入（等主畫面出現）。
- 在客戶端重新整理或重新連線 MCP 伺服器。
- 部分客戶端不會自動處理 `notifications/tools/list_changed`。新增工具後，請手動重新整理工具清單。
- 查看 Godot 輸出視窗（或終端機）有沒有錯誤訊息。

## 5. 我新增的工具沒有出現

- GDScript 有語法錯誤時，整個腳本會載入失敗。先看 Godot 的 **偵錯程式 → 錯誤** 分頁。
- 輸入 schema 一定要有 `"type": "object"`。
- 工具名稱不可與既有工具重複。
- 儲存腳本後，要**重新執行遊戲**（Level 2 的程式碼不會熱重載）。

## 6. AI 呼叫工具，但遊戲沒有反應

- 修改節點、場景的操作要在主執行緒執行，請使用 `call_deferred()`，或 `await get_tree().process_frame`。
- 看看工具回傳的內容是否有 `isError: true` 與錯誤訊息。

## 7. AI 回應很慢，或說內容太長

- 查詢場景樹時，請限制深度或數量（`get_tree` 有 `max_depth`、`page`、`page_size` 參數）。
- 請 AI 先問小範圍，再逐步展開，不要一次要求整個場景。

---

## 還是不行？

1. 在工作坊聊天室貼上：作業系統、Godot 版本、客戶端名稱、`precheck.sh` 的輸出。
2. 先用下面的指令確認伺服器本身正常，這樣可以分辨是遊戲端還是客戶端的問題：

   ```bash
   curl -s -X POST http://127.0.0.1:9090/sse \
     -H 'Content-Type: application/json' \
     -H 'Accept: application/json, text/event-stream' \
     -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}'
   ```

   有回傳含 `protocolVersion` 的 JSON，代表伺服器正常，問題出在客戶端設定。
