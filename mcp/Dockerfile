FROM python:3.14-slim AS base
WORKDIR /service
ENV PYTHONDONTWRITEBYTECODE=1 PYTHONUNBUFFERED=1
COPY requirements.txt .
RUN pip install --no-cache-dir --only-binary=:all: -r requirements.txt

FROM base AS tests
COPY requirements-test.txt .
RUN pip install --no-cache-dir --only-binary=:all: -r requirements-test.txt
COPY . .
USER 65534:65534
CMD ["python", "-m", "pytest", "-q", "-p", "no:cacheprovider"]

FROM base AS server
COPY app ./app
USER 65534:65534
CMD ["python", "-m", "app.server"]
