from fastapi import FastAPI

app = FastAPI(
    title="PingMe API",
    description="Backend API for PingMe",
    version="0.1.0",
)


@app.get("/")
async def root():
    return {
        "message": "Welcome to PingMe API"
    }


@app.get("/health")
async def health():
    return {
        "status": "healthy"
    }