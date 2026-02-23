# Agent Memory Service

A WebSocket-based service for tracking agent thoughts, decisions, jobs, and blockers.

## Features

- **Real-time communication** via WebSocket
- **Agent memory persistence** with ChromaDB
- **Job tracking** with status updates
- **Blocker reporting** with escalation
- **Thought logging** for agent introspection
- **REST API** for querying agent state

## Architecture

```
┌─────────────────┐     WebSocket      ┌──────────────────┐
│  MasterClaw     │ ◄────────────────► │  Agent Memory    │
│  Agents         │                    │  Service         │
└─────────────────┘                    └────────┬─────────┘
                                                │
                     ┌──────────────────────────┼──────────┐
                     │                          │          │
                     ▼                          ▼          ▼
               ┌─────────┐              ┌──────────┐ ┌─────────┐
               │ChromaDB │              │  SQLite  │ │  Redis  │
               │(Vectors)│              │ (Events) │ │ (Queue) │
               └─────────┘              └──────────┘ └─────────┘
```

## Quick Start

```bash
# Start the service
docker-compose -f docker-compose.agent-memory.yml up -d

# Test WebSocket connection
wscat -c ws://localhost:8080/ws/agent/test-agent

# Send a thought
{"type": "thought", "content": "Analyzing infrastructure...", "priority": "normal"}
```

## API Endpoints

### WebSocket Events

**Agent → Server:**
- `thought` - Log agent thought/process
- `job_start` - Begin tracking a job
- `job_update` - Update job progress
- `job_complete` - Mark job as done
- `blocker` - Report a blocker
- `desire` - Express a need/want
- `heartbeat` - Keep connection alive

**Server → Agent:**
- `ack` - Acknowledgment
- `broadcast` - Message from another agent
- `command` - Instruction from Rex
- `memory_query` - Response to memory search

### REST Endpoints

- `GET /agents` - List all agents
- `GET /agents/:id/memory` - Get agent memory
- `GET /agents/:id/jobs` - Get agent jobs
- `GET /agents/:id/blockers` - Get active blockers
- `POST /query` - Query across all agent memories
- `GET /dashboard` - Web dashboard

## Environment Variables

| Variable | Default | Description |
|----------|---------|-------------|
| `PORT` | 8080 | HTTP/WebSocket port |
| `CHROMA_URL` | http://chroma:8000 | ChromaDB endpoint |
| `REDIS_URL` | redis:6379 | Redis endpoint |
| `DB_PATH` | /data/agent-memory.db | SQLite database path |
| `LOG_LEVEL` | INFO | Logging level |
| `MAX_MEMORY_ITEMS` | 10000 | Per-agent memory limit |

## Integration

See `docs/integration.md` for connecting agents to this service.
