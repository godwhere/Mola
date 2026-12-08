# Mola Server

这是可选的本机联调服务。离线体验 iOS 演示版无需启动它。请使用 Python 3.11+ 和独立的本地 PostgreSQL 数据库。

```sh
cd Server
python3 -m venv .venv
source .venv/bin/activate
python -m pip install -r requirements.txt
cp .env.example .env
```

编辑 `.env`，填写本机数据库地址、至少 32 字节随机签名密钥和至少 16 字节的随机联调密钥。保留示例的 fixture 评估提供方及关闭商业功能的设置，不要提交 `.env` 或把测试服务暴露到公网。

```sh
source .env
python -m mola_server.migrate
python -m uvicorn mola_server.api:create_app --factory --host 127.0.0.1 --port 8789 --no-access-log
```

如需联调异步文字反馈，在另一个终端启用相同虚拟环境、加载同一份配置并运行 `python -m mola_server.worker`。Xcode 调试 scheme 运行参数可以填写 `-mola-server-url http://127.0.0.1:8789`。fixture 只返回联调文本，不是正式评分。
