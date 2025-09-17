# Whisper Server Load Balancer - Planning Document

## Executive Summary

A process management and load balancing application for Whisper Server instances that automatically recycles workers after N transcriptions to maintain optimal transcription quality and prevent degradation from long-running inference processes.

## Core Requirements

### Functional Requirements

1. **Process Pool Management**
   - Spawn and manage 1-N whisper-server processes
   - Each process runs on a unique port
   - Support for heterogeneous model configurations per process
   - Graceful process startup with health verification

2. **Load Balancing**
   - Round-robin request distribution
   - Request counting per worker
   - Automatic worker recycling after N requests
   - Zero-downtime worker replacement

3. **Health & Quality Management**
   - Prevent transcription quality degradation
   - Health checks for each worker process
   - Request success/failure tracking
   - Automatic unhealthy worker replacement

### Non-Functional Requirements

- High availability (99.9% uptime)
- Sub-second request routing latency
- Configurable resource limits per worker
- Observable metrics and logging
- Graceful shutdown handling

## Technical Architecture

### Component Design

```
┌─────────────────────────────────────────────────────────┐
│                   Load Balancer Core                     │
├─────────────────────────────────────────────────────────┤
│  ┌─────────────┐  ┌──────────────┐  ┌──────────────┐  │
│  │   HTTP API  │  │ Process Pool │  │ Health Check │  │
│  │   Gateway   │  │   Manager    │  │   Monitor    │  │
│  └──────┬──────┘  └──────┬───────┘  └──────┬───────┘  │
│         │                 │                  │          │
│  ┌──────▼─────────────────▼──────────────────▼──────┐  │
│  │           Worker Process Orchestrator             │  │
│  └────────────────────┬──────────────────────────────┘  │
│                       │                                  │
└───────────────────────┼──────────────────────────────────┘
                        │
        ┌───────────────┼───────────────┐
        │               │               │
    ┌───▼────┐    ┌────▼────┐    ┌────▼────┐
    │Worker 1│    │Worker 2 │    │Worker N │
    │Port:9001│   │Port:9002│    │Port:900N│
    └─────────┘   └──────────┘   └──────────┘
```

### Core Modules

#### 1. Process Pool Manager

```yaml
responsibilities:
  - Spawn whisper-server processes with unique configurations
  - Track process lifecycle (PID, port, status, request_count)
  - Handle process termination and replacement
  - Resource allocation and limits enforcement

key_methods:
  - spawn_worker(config: WorkerConfig) -> Worker
  - terminate_worker(worker_id: str, graceful: bool)
  - replace_worker(worker_id: str) -> Worker
  - get_available_worker() -> Worker
```

#### 2. Load Balancer Gateway

```yaml
responsibilities:
  - HTTP/WebSocket request reception
  - Round-robin worker selection
  - Request proxying with timeout handling
  - Request counting and metrics

key_methods:
  - handle_request(request: Request) -> Response
  - select_worker() -> Worker
  - proxy_to_worker(worker: Worker, request: Request) -> Response
  - increment_request_count(worker_id: str)
```

#### 3. Health Monitor

```yaml
responsibilities:
  - Periodic health checks (HTTP GET /health)
  - Transcription quality verification
  - Worker performance metrics
  - Failure detection and alerting

key_methods:
  - check_worker_health(worker: Worker) -> HealthStatus
  - verify_transcription_quality(worker: Worker) -> QualityScore
  - mark_unhealthy(worker_id: str)
  - get_metrics() -> MetricsSnapshot
```

## Configuration Schema

```yaml
# config.yaml
load_balancer:
  host: "0.0.0.0"
  port: 8080
  max_request_queue: 1000
  request_timeout_ms: 30000

worker_pool:
  min_workers: 2
  max_workers: 8
  recycle_after_requests: 100 # N transcriptions before recycling
  startup_timeout_ms: 30000
  shutdown_grace_period_ms: 10000

  worker_defaults:
    model: "models/ggml-large-v3-turbo.bin"
    threads: 4
    extra_args: "-bo 1 -bs 1 --no-context"

  workers:
    - id: "worker_1"
      port: 9001
      model: "models/ggml-large-v3-turbo.bin"
      threads: 8
      gpu_enabled: true

    - id: "worker_2"
      port: 9002
      model: "models/ggml-base.en.bin"
      threads: 4
      gpu_enabled: false

health_check:
  interval_ms: 5000
  timeout_ms: 2000
  max_failures: 3
  endpoint: "/health"

monitoring:
  metrics_port: 9090
  log_level: "info"
  enable_prometheus: true
```

## API Specification

### Client-Facing API

```http
POST /v1/audio/transcriptions
Content-Type: multipart/form-data

{
  "file": <audio_file>,
  "model": "whisper-1",  # optional, for OpenAI compatibility
  "language": "en",      # optional
  "response_format": "json" | "text" | "srt" | "vtt"
}

Response:
{
  "text": "transcribed text",
  "segments": [...],
  "language": "en",
  "duration": 4.5,
  "worker_id": "worker_1"  # for debugging
}
```

### Management API

```http
GET /admin/status
Response:
{
  "workers": [
    {
      "id": "worker_1",
      "pid": 12345,
      "port": 9001,
      "status": "healthy",
      "requests_processed": 45,
      "requests_until_recycle": 55,
      "uptime_seconds": 3600
    }
  ],
  "total_requests": 12456,
  "active_requests": 3
}

POST /admin/workers/{worker_id}/recycle
# Manually trigger worker recycling

POST /admin/pool/resize
{
  "target_size": 5
}
```

## Worker Lifecycle Management

### Startup Sequence

```python
1. Validate worker configuration
2. Allocate port and resources
3. Spawn whisper-server process with args
4. Wait for health check pass (with timeout)
5. Register worker in pool
6. Enable for request routing
```

### Recycling Strategy

```python
def should_recycle_worker(worker):
    return any([
        worker.request_count >= config.recycle_after_requests,
        worker.consecutive_failures > config.max_failures,
        worker.memory_usage > config.memory_limit,
        worker.uptime > config.max_uptime_hours * 3600
    ])

def recycle_worker(worker):
    # 1. Spawn replacement worker
    new_worker = spawn_worker(worker.config)

    # 2. Wait for new worker health check
    wait_for_healthy(new_worker)

    # 3. Stop routing to old worker
    worker.accepting_requests = False

    # 4. Wait for in-flight requests
    wait_for_requests_complete(worker)

    # 5. Terminate old worker
    terminate_worker(worker, graceful=True)

    # 6. Update routing table
    replace_in_pool(worker, new_worker)
```

## Monitoring & Observability

### Key Metrics

```yaml
system_metrics:
  - lb_requests_total
  - lb_requests_duration_seconds
  - lb_active_requests
  - lb_request_queue_size

worker_metrics:
  - worker_requests_total{worker_id}
  - worker_request_duration_seconds{worker_id}
  - worker_failures_total{worker_id}
  - worker_recycles_total{worker_id}
  - worker_uptime_seconds{worker_id}
  - worker_memory_bytes{worker_id}
  - worker_cpu_percent{worker_id}

quality_metrics:
  - transcription_confidence_score{worker_id}
  - transcription_errors_total{worker_id}
```

### Logging Strategy

```yaml
structured_logs:
  - request_received: { timestamp, request_id, client_ip }
  - worker_selected: { request_id, worker_id, queue_depth }
  - request_completed: { request_id, duration_ms, status }
  - worker_recycled: { worker_id, reason, request_count }
  - health_check_failed: { worker_id, error, consecutive_failures }
```

## Implementation Phases

### Phase 1: Core Process Management (Week 1-2)

- [ ] Basic process spawning and management
- [ ] Worker configuration parsing
- [ ] Simple round-robin load balancing
- [ ] Basic health checks

### Phase 2: Request Routing (Week 2-3)

- [ ] HTTP gateway implementation
- [ ] Request proxying with streaming support
- [ ] Request counting and limits
- [ ] Error handling and retries

### Phase 3: Lifecycle Management (Week 3-4)

- [ ] Automatic worker recycling
- [ ] Graceful shutdown handling
- [ ] Zero-downtime replacement
- [ ] Resource limit enforcement

### Phase 4: Monitoring & Production (Week 4-5)

- [ ] Prometheus metrics export
- [ ] Structured logging
- [ ] Admin API endpoints
- [ ] Docker containerization
- [ ] Kubernetes manifests

## Technology Stack

### Recommended

```yaml
language: Go or Rust
  reason: "Excellent concurrency, low overhead, good HTTP libraries"

http_framework:
  - Go: gin or fiber
  - Rust: actix-web or axum

process_management:
  - Native OS process management
  - Consider: systemd integration for production

monitoring:
  - Prometheus for metrics
  - Grafana for dashboards
  - Structured JSON logging

deployment:
  - Docker with multi-stage builds
  - Kubernetes StatefulSet or Deployment
  - Helm chart for configuration
```

## Testing Strategy

### Unit Tests

- Process spawn/termination logic
- Load balancing algorithms
- Configuration parsing
- Health check logic

### Integration Tests

- End-to-end transcription flow
- Worker recycling scenarios
- Failure recovery
- Concurrent request handling

### Load Tests

```bash
# Verify no degradation under load
k6 run --vus 50 --duration 30m load_test.js

# Verify recycling maintains quality
./quality_test.sh --requests 1000 --assert-no-degradation
```

### Chaos Testing

- Random worker kills
- Network partitions
- Resource exhaustion
- Slow/hanging requests

## Deployment Considerations

### Docker Compose (Development)

```yaml
version: "3.8"
services:
  whisper-lb:
    build: .
    ports:
      - "8080:8080"
      - "9090:9090" # metrics
    volumes:
      - ./models:/models
      - ./config.yaml:/app/config.yaml
    environment:
      - LOG_LEVEL=debug
```

### Kubernetes (Production)

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: whisper-lb
spec:
  replicas: 1 # Single LB instance
  template:
    spec:
      containers:
        - name: whisper-lb
          resources:
            requests:
              memory: "4Gi"
              cpu: "2"
            limits:
              memory: "32Gi"
              cpu: "16"
```

## Security Considerations

1. **Process Isolation**
   - Separate user/group for worker processes
   - Filesystem restrictions
   - Network namespace isolation

2. **API Security**
   - Rate limiting per client
   - API key authentication for admin endpoints
   - Request size limits

3. **Resource Protection**
   - Memory limits per worker
   - CPU quotas
   - Disk usage monitoring

## Success Metrics

1. **Quality Metrics**
   - Transcription accuracy remains >95% after 1000 requests
   - No degradation in processing speed over time

2. **Operational Metrics**
   - 99.9% uptime
   - <100ms routing overhead
   - Zero-downtime deployments

3. **Resource Efficiency**
   - <10% CPU overhead for load balancer
   - Memory usage stable over time
   - Automatic scaling based on load

## Open Questions & Decisions

1. **Routing Algorithm**: Stick with round-robin or implement least-connections?
2. **Worker Heterogeneity**: Support different models per worker?
3. **Request Affinity**: Any need for session stickiness?
4. **Streaming Support**: Handle streaming transcription responses?
5. **Distributed Mode**: Multiple LB instances with shared state?

## Next Steps

1. Review and finalize requirements with stakeholders
2. Choose implementation language and framework
3. Set up repository and CI/CD pipeline
4. Begin Phase 1 implementation
5. Create monitoring dashboard templates

---

_Document Version: 1.0_  
_Last Updated: [Current Date]_  
_Status: Draft - Ready for Review_

