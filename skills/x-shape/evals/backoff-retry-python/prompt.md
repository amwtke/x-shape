---
tags: [skill-creator]
max_turns: 40
timeout_seconds: 1200
allowed_tools: [Read, Glob, Grep, Skill, Write, Edit, Bash]
---

我们订单服务是 Python 写的（FastAPI + SQLAlchemy，PostgreSQL）。支付成功以后要调物流系统建运单，物流那边偶尔超时，或者回 503。

帮我写一个调用封装：失败了隔一会儿再试，最多 3 次，总共别超过 10 秒；三次都不行就开一张人工工单（我们有个 `tickets.open(order_no, reason)` 可以调）。

物流接口是 `POST /waybills`，他们说支持在请求头里传 `Idempotency-Key`。HTTP 客户端用 httpx。给我能直接放进项目的代码和 pytest 测试。
