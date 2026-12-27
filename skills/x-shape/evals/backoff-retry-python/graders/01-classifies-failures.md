---
type: llm
focus: trace
weight: 1
---

代码里把失败分了类：参数错误这类确定做不成的失败（例如 HTTP 400、422）不重试，只调用一次就结束。
