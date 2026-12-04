"""
PingMe development server.

Usage (from any folder):
    python backend/run.py

Uses the selector event loop because async psycopg cannot run on the
default Windows Proactor loop. On Linux and macOS this is the normal loop.
"""

import os
from pathlib import Path

import uvicorn

BACKEND_DIR = Path(__file__).resolve().parent

if __name__ == "__main__":
    uvicorn.run(
        "app.main:app",
        app_dir=str(BACKEND_DIR),
        host=os.getenv("HOST", "0.0.0.0"),
        port=int(os.getenv("PORT", "8000")),
        reload=os.getenv("RELOAD", "1") == "1",
        reload_dirs=[str(BACKEND_DIR / "app")],
        loop="asyncio:SelectorEventLoop",
        ws_max_size=64 * 1024,
    )
