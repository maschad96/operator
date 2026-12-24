FROM python:3.12-slim

WORKDIR /app
ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    OPERATOR_HOST=0.0.0.0 \
    OPERATOR_PORT=8787

COPY pyproject.toml ./
RUN pip install --no-cache-dir fastapi uvicorn[standard] httpx pydantic

COPY app ./app
RUN mkdir -p /app/data /app/scratch && useradd -m -u 1000 operator && chown -R operator:operator /app
USER operator

EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
  CMD python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8787/api/health', timeout=2)"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8787"]
