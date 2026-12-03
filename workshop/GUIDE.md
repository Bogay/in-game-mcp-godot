# 工作坊指南：讓 AI 走進你的 Godot 遊戲

用 MCP（Model Context Protocol）讓 AI 客戶端即時讀取並操作執行中的 Godot 遊戲。

**時間：** 90 分鐘
**你需要：** Godot 4.6 以上、一個支援 MCP 的 AI 客戶端（Claude Code、VS Code Copilot、Antigravity 等）
**遇到問題：** 先看 [TROUBLESHOOTING.md](TROUBLESHOOTING.md)，再到聊天室發問。

> 每個步驟結尾有「✅ 檢查點」。完成後請在聊天室回報，我會依大家的進度調整節奏。

---

## 流程總覽

| 時間 | 內容 |
|---|---|
| 0–10 | 環境檢查 |
| 10–25 | 示範與概念：MCP 是什麼 |
| 25–45 | **Level 1**：連線並向 AI 提問 |
| 45–50 | 問題時間 |
| 50–75 | **Level 2**：自己寫三個工具 |
| 75–85 | 示範：進階功能 |
| 85–90 | 安全性與下一步 |

---

## 步驟 0：環境檢查（先做完再來）

在專案資料夾執行：

```bash
./workshop/precheck.sh
```

三項都顯示 `[OK]` 才算通過。失敗的話請看 [TROUBLESHOOTING.md](TROUBLESHOOTING.md)。

✅ **檢查點：** `All checks passed.`

---

## 概念：MCP 在遊戲裡做什麼

```
AI 客戶端  ⇄  HTTP (/sse)  ⇄  MCPServer（Autoload）  ⇄  工具 / 資源  ⇄  你的遊戲
```

- **工具（Tool）：** AI 可以「呼叫」的動作，例如治療玩家、生成敵人。
- **資源（Resource）：** AI 可以「讀取」的狀態，例如遊戲狀態、設定。
- **動態註冊：** 遊戲執行中新增或移除工具，客戶端會收到 `list_changed` 通知並重新取得清單。

三條必須遵守的規則（這份專案的設計原則）：

1. **執行緒安全：** 改節點、生成物件、切換場景，要用 `call_deferred()`，不要直接做。
2. **保護 context：** 查詢要有分頁、深度限制或範圍過濾，不要一次丟整個場景給 AI。
3. **Schema 要有效：** 每個工具的輸入 schema 至少要是 `{"type": "object"}`。

---

## Level 1：連線並向 AI 提問（所有人都要做）

### 1-1　啟動遊戲

我們使用起始專案（已經有兩個範例工具）：

```bash
godot --path . res://workshop/starter/workshop_game.tscn
```

或在 Godot 編輯器開啟 `res://workshop/starter/workshop_game.tscn`，再按 **F6**（執行目前場景）。

> 注意：按 F5 會執行專案的主場景（AoE 示範），不是這個練習場景。

另開一個終端機驗證伺服器：

```bash
./workshop/precheck.sh --server
```

✅ **檢查點：** `Server answered the initialize request`

### 1-2　設定你的 AI 客戶端

伺服器位址：`http://127.0.0.1:9090/sse`（傳輸類型：HTTP）

**Claude Code**（專案根目錄已有 `.mcp.json`，也可用指令）：

```bash
claude mcp add --transport http godot-mcp http://127.0.0.1:9090/sse
```

**VS Code Copilot**（`.vscode/mcp.json`）：

```json
{
  "servers": {
    "godot-mcp": { "url": "http://127.0.0.1:9090/sse" }
  }
}
```

**遠端連線（選讀）：** 伺服器跑在另一台機器或 VM 時，請用環境變數 `MCP_AUTH_TOKEN` 設定密碼再啟動遊戲（不要用 `--mcp-auth-token=`，它會出現在 `ps` 的行程列表中），客戶端則要送出 `Authorization: Bearer <密碼>` 標頭：

```bash
claude mcp add --transport http godot-mcp http://<主機>:9090/sse --header "Authorization: Bearer $MCP_AUTH_TOKEN"
```

VS Code 則在 `.vscode/mcp.json` 的伺服器設定加上 `"headers": { "Authorization": "Bearer ${input:godot-mcp-token}" }`，並在 `"inputs"` 宣告 `{ "id": "godot-mcp-token", "type": "promptString", "password": true }`。本機上課不需要這一步。

**Antigravity 與其他客戶端：** 請看 `workshop/clients/`（之後補上），或選擇「HTTP / Streamable HTTP」類型並填入上面的網址。

✅ **檢查點：** 客戶端的 MCP 清單顯示 `get_player_status` 與 `teleport_player`。

### 1-3　跟 AI 對話

試試這些提示（可以用中文）：

1. 「玩家現在的狀態是什麼？」
2. 「把玩家傳送到畫面左上角附近。」
3. 「場上有幾隻敵人？離玩家最近的是哪一隻？」
4. 「請幫我分析：玩家現在安全嗎？」

觀察：

- AI 呼叫了哪個工具？傳了什麼參數？
- 遊戲右側的記錄面板，是否出現 `AI: call ...`？
- 玩家方塊真的移動了嗎？

✅ **檢查點：** 你看到玩家被傳送，並且記錄面板有 AI 的呼叫紀錄。

---

## Level 2：自己寫三個工具

你的任務：打開 `workshop/starter/workshop_game.gd`，找到檔案最後的 **WORKSHOP EXERCISES** 區塊。

請參考同一個函式裡的 `get_player_status` 與 `teleport_player`，寫出三個新工具。

> 💡 **歡迎請 AI 幫你寫！** 把範例工具和 TODO 註解貼給 AI（或讓 AI 讀這個檔案），請它照格式新增。重點是你要看得懂它寫的內容，並且驗證它。
>
> ⚠️ 請**不要**參考 `addons/mcp_server/examples/demo_game.gd`，那裡已經有答案。

每次儲存後，**要重新執行遊戲**，再到客戶端重新整理 MCP 工具清單。

### 工具 1（簡單）：`heal_player`

- 輸入：`amount`（整數）
- 行為：增加 `player_health`，上限為 `player_max_health`
- 回傳：新的血量

測試提示：「把玩家補 30 點血。」

✅ **檢查點：** 右側血量條增加，且不會超過上限。

### 工具 2（中等）：`spawn_enemy`

- 輸入：`name`（字串）、`x`（數字）、`y`（數字）
- 行為：在指定位置生成敵人
- 提示：用 `call_deferred("_spawn_enemy_internal", name, Vector2(x, y))`，並把座標限制在遊戲範圍內

**思考：** 為什麼要用 `call_deferred`？如果直接呼叫，會發生什麼事？

測試提示：「在玩家右邊 100 像素的地方生成一隻叫 Orc 的敵人。」

✅ **檢查點：** 畫面上出現紅色方塊，名稱為 Orc。

### 工具 3（中等）：`get_nearby_enemies`

- 輸入：`radius`、`page`、`page_size`（都是選填）
- 行為：回傳玩家附近的敵人，由近到遠排序，並支援分頁
- 要求：限制 `radius` 和 `page_size` 的上限，避免回傳過多資料
- 回傳：包含 `total`、`page`、`page_size`、`enemies`

測試提示：

1. 「先生成 20 隻敵人，然後告訴我離玩家最近的 5 隻。」
2. 「再給我下一頁。」

**思考：** 如果沒有分頁，生成 500 隻敵人再查詢，會發生什麼事？

✅ **檢查點：** AI 能用 `page` 取得第二頁，而且資料量有被限制。

### 卡住了？

- 比對答案：`workshop/solution/workshop_game.gd`（先自己試十分鐘再看）。
- 工具沒出現：看 [TROUBLESHOOTING.md](TROUBLESHOOTING.md) 第 5 節。

### 提早完成？挑戰題

- 寫一個 `damage_player` 工具，並在回傳中說明剩餘血量。
- 用 `MCPServer.register_dynamic_resource(...)` 新增一個「遊戲狀態」資源，讓 AI 不需要呼叫工具就能讀取。
- 在遊戲中途新增或移除工具，觀察客戶端是否更新清單。

---

## 進階示範（由講者展示，帶回家自己試）

| 主題 | 位置 | 內容 |
|---|---|---|
| AI 玩即時戰略 | `addons/mcp_server/examples/aoe_demo.tscn` | 資源 + 工具，AI 讀取單位並下指令 |
| MCP App 小工具 | `addons/mcp_server/examples/mcp_app_demo.tscn` | 在客戶端內嵌 HTML 控制面板 |
| C# 工具 | `addons/mcp_server/examples/CSharpToolExample.cs` | 需要 Godot .NET 版 |
| WebMCP | `addons/mcp_server/core/mcp_webmcp_bridge.gd` | Web 匯出時使用瀏覽器內建 MCP |

---

## 安全性與注意事項

- 預設只綁定 `127.0.0.1`，並且只接受 `localhost` 等主機名稱。**不要**在公開網路上暴露它。
- AI 能做的事，就是你註冊的工具能做的事。只開放你願意讓 AI 執行的操作。
- 修改遊戲狀態的工具，請在回傳中清楚說明做了什麼，方便除錯與稽核。
- 發布遊戲時，考慮把 `auto_start` 關掉，或只在除錯版本啟用。

---

## 下一步

- 專案說明與架構：[README.md](../README.md)
- 範例程式：`addons/mcp_server/examples/`
- 執行一致性測試：`./run_conformance_tests.sh`
- 實作你自己的遊戲工具，並分享給大家！
