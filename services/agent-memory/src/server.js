/**
 * MasterClaw Agent Memory Service
 * WebSocket hub for agent communication and memory persistence
 */

const WebSocket = require('ws');
const express = require('express');
const http = require('http');
const path = require('path');
const sqlite3 = require('sqlite3').verbose();
const { v4: uuidv4 } = require('uuid');
const winston = require('winston');
const cors = require('cors');
const helmet = require('helmet');
const compression = require('compression');

// Configuration
const PORT = process.env.PORT || 8080;
const DB_PATH = process.env.DB_PATH || '/data/agent-memory.db';
const LOG_LEVEL = process.env.LOG_LEVEL || 'info';
const MAX_MEMORY_ITEMS = parseInt(process.env.MAX_MEMORY_ITEMS) || 10000;
const GATEWAY_TOKEN = process.env.GATEWAY_TOKEN;

// Logger
const logger = winston.createLogger({
  level: LOG_LEVEL,
  format: winston.format.combine(
    winston.format.timestamp(),
    winston.format.json()
  ),
  transports: [
    new winston.transports.Console(),
    new winston.transports.File({ filename: '/data/agent-memory.log' })
  ]
});

// Database setup
const db = new sqlite3.Database(DB_PATH, (err) => {
  if (err) {
    logger.error('Failed to open database:', err);
    process.exit(1);
  }
  logger.info('Connected to SQLite database');
});

// Initialize database tables
db.serialize(() => {
  // Agents table
  db.run(`CREATE TABLE IF NOT EXISTS agents (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    type TEXT,
    status TEXT DEFAULT 'active',
    last_seen DATETIME DEFAULT CURRENT_TIMESTAMP,
    metadata TEXT,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP
  )`);

  // Memory entries table
  db.run(`CREATE TABLE IF NOT EXISTS memories (
    id TEXT PRIMARY KEY,
    agent_id TEXT NOT NULL,
    type TEXT NOT NULL,
    content TEXT NOT NULL,
    priority TEXT DEFAULT 'normal',
    metadata TEXT,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (agent_id) REFERENCES agents(id)
  )`);

  // Jobs table
  db.run(`CREATE TABLE IF NOT EXISTS jobs (
    id TEXT PRIMARY KEY,
    agent_id TEXT NOT NULL,
    title TEXT NOT NULL,
    description TEXT,
    status TEXT DEFAULT 'pending',
    progress INTEGER DEFAULT 0,
    result TEXT,
    started_at DATETIME,
    completed_at DATETIME,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (agent_id) REFERENCES agents(id)
  )`);

  // Blockers table
  db.run(`CREATE TABLE IF NOT EXISTS blockers (
    id TEXT PRIMARY KEY,
    agent_id TEXT NOT NULL,
    title TEXT NOT NULL,
    description TEXT,
    severity TEXT DEFAULT 'medium',
    status TEXT DEFAULT 'active',
    resolved_at DATETIME,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (agent_id) REFERENCES agents(id)
  )`);

  // Desires/Wants table
  db.run(`CREATE TABLE IF NOT EXISTS desires (
    id TEXT PRIMARY KEY,
    agent_id TEXT NOT NULL,
    description TEXT NOT NULL,
    priority TEXT DEFAULT 'normal',
    status TEXT DEFAULT 'pending',
    fulfilled_at DATETIME,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    FOREIGN KEY (agent_id) REFERENCES agents(id)
  )`);

  // Create indexes
  db.run(`CREATE INDEX IF NOT EXISTS idx_memories_agent ON memories(agent_id)`);
  db.run(`CREATE INDEX IF NOT EXISTS idx_memories_type ON memories(type)`);
  db.run(`CREATE INDEX IF NOT EXISTS idx_jobs_agent ON jobs(agent_id)`);
  db.run(`CREATE INDEX IF NOT EXISTS idx_blockers_agent ON blockers(agent_id)`);
  db.run(`CREATE INDEX IF NOT EXISTS idx_blockers_status ON blockers(status)`);
});

// Express app
const app = express();
app.use(helmet());
app.use(cors());
app.use(compression());
app.use(express.json());

// Connected WebSocket clients
const clients = new Map();

// ============================================
// REST API Endpoints
// ============================================

// Health check
app.get('/health', (req, res) => {
  res.json({
    status: 'healthy',
    timestamp: new Date().toISOString(),
    connectedAgents: clients.size,
    uptime: process.uptime()
  });
});

// List all agents
app.get('/agents', (req, res) => {
  db.all(
    `SELECT a.*, 
      (SELECT COUNT(*) FROM memories WHERE agent_id = a.id) as memory_count,
      (SELECT COUNT(*) FROM jobs WHERE agent_id = a.id AND status != 'completed') as active_jobs,
      (SELECT COUNT(*) FROM blockers WHERE agent_id = a.id AND status = 'active') as active_blockers
    FROM agents a ORDER BY last_seen DESC`,
    [],
    (err, rows) => {
      if (err) {
        logger.error('Error fetching agents:', err);
        return res.status(500).json({ error: 'Database error' });
      }
      res.json(rows);
    }
  );
});

// Get specific agent
app.get('/agents/:id', (req, res) => {
  const { id } = req.params;
  db.get('SELECT * FROM agents WHERE id = ?', [id], (err, row) => {
    if (err) {
      return res.status(500).json({ error: 'Database error' });
    }
    if (!row) {
      return res.status(404).json({ error: 'Agent not found' });
    }
    res.json(row);
  });
});

// Get agent memories
app.get('/agents/:id/memories', (req, res) => {
  const { id } = req.params;
  const { type, limit = 50, offset = 0 } = req.query;
  
  let sql = 'SELECT * FROM memories WHERE agent_id = ?';
  const params = [id];
  
  if (type) {
    sql += ' AND type = ?';
    params.push(type);
  }
  
  sql += ' ORDER BY created_at DESC LIMIT ? OFFSET ?';
  params.push(parseInt(limit), parseInt(offset));
  
  db.all(sql, params, (err, rows) => {
    if (err) {
      return res.status(500).json({ error: 'Database error' });
    }
    res.json(rows);
  });
});

// Get agent jobs
app.get('/agents/:id/jobs', (req, res) => {
  const { id } = req.params;
  const { status } = req.query;
  
  let sql = 'SELECT * FROM jobs WHERE agent_id = ?';
  const params = [id];
  
  if (status) {
    sql += ' AND status = ?';
    params.push(status);
  }
  
  sql += ' ORDER BY created_at DESC';
  
  db.all(sql, params, (err, rows) => {
    if (err) {
      return res.status(500).json({ error: 'Database error' });
    }
    res.json(rows);
  });
});

// Get agent blockers
app.get('/agents/:id/blockers', (req, res) => {
  const { id } = req.params;
  const { status = 'active' } = req.query;
  
  db.all(
    'SELECT * FROM blockers WHERE agent_id = ? AND status = ? ORDER BY created_at DESC',
    [id, status],
    (err, rows) => {
      if (err) {
        return res.status(500).json({ error: 'Database error' });
      }
      res.json(rows);
    }
  );
});

// Get agent desires
app.get('/agents/:id/desires', (req, res) => {
  const { id } = req.params;
  const { status = 'pending' } = req.query;
  
  db.all(
    'SELECT * FROM desires WHERE agent_id = ? AND status = ? ORDER BY priority DESC, created_at DESC',
    [id, status],
    (err, rows) => {
      if (err) {
        return res.status(500).json({ error: 'Database error' });
      }
      res.json(rows);
    }
  );
});

// Query across all memories
app.post('/query', (req, res) => {
  const { q, type, agent_id, limit = 20 } = req.body;
  
  let sql = 'SELECT m.*, a.name as agent_name FROM memories m JOIN agents a ON m.agent_id = a.id WHERE 1=1';
  const params = [];
  
  if (q) {
    sql += ' AND m.content LIKE ?';
    params.push(`%${q}%`);
  }
  
  if (type) {
    sql += ' AND m.type = ?';
    params.push(type);
  }
  
  if (agent_id) {
    sql += ' AND m.agent_id = ?';
    params.push(agent_id);
  }
  
  sql += ' ORDER BY m.created_at DESC LIMIT ?';
  params.push(parseInt(limit));
  
  db.all(sql, params, (err, rows) => {
    if (err) {
      return res.status(500).json({ error: 'Database error' });
    }
    res.json(rows);
  });
});

// Global stats
app.get('/stats', (req, res) => {
  db.get(`SELECT 
    (SELECT COUNT(*) FROM agents) as total_agents,
    (SELECT COUNT(*) FROM agents WHERE status = 'active') as active_agents,
    (SELECT COUNT(*) FROM memories) as total_memories,
    (SELECT COUNT(*) FROM jobs WHERE status != 'completed') as active_jobs,
    (SELECT COUNT(*) FROM jobs WHERE status = 'completed') as completed_jobs,
    (SELECT COUNT(*) FROM blockers WHERE status = 'active') as active_blockers,
    (SELECT COUNT(*) FROM desires WHERE status = 'pending') as pending_desires
  `, [], (err, row) => {
    if (err) {
      return res.status(500).json({ error: 'Database error' });
    }
    res.json(row);
  });
});

// Broadcast message to all agents (admin only)
app.post('/broadcast', (req, res) => {
  const { message, from = 'system' } = req.body;
  
  // Validate gateway token if provided
  const authHeader = req.headers.authorization;
  if (GATEWAY_TOKEN && authHeader !== `Bearer ${GATEWAY_TOKEN}`) {
    return res.status(401).json({ error: 'Unauthorized' });
  }
  
  const broadcast = {
    type: 'broadcast',
    from,
    content: message,
    timestamp: new Date().toISOString()
  };
  
  let sent = 0;
  clients.forEach((client, agentId) => {
    if (client.readyState === WebSocket.OPEN) {
      client.send(JSON.stringify(broadcast));
      sent++;
    }
  });
  
  logger.info(`Broadcast sent to ${sent} agents`, { from, message: message.substring(0, 100) });
  res.json({ success: true, recipients: sent });
});

// Resolve blocker
app.post('/blockers/:id/resolve', (req, res) => {
  const { id } = req.params;
  const { resolution } = req.body;
  
  db.run(
    `UPDATE blockers SET status = 'resolved', resolved_at = CURRENT_TIMESTAMP, 
     description = description || '\n\nResolution: ' || ? WHERE id = ?`,
    [resolution, id],
    function(err) {
      if (err) {
        return res.status(500).json({ error: 'Database error' });
      }
      if (this.changes === 0) {
        return res.status(404).json({ error: 'Blocker not found' });
      }
      res.json({ success: true, message: 'Blocker resolved' });
    }
  );
});

// ============================================
// WebSocket Server
// ============================================

const server = http.createServer(app);
const wss = new WebSocket.Server({ server, path: '/ws' });

wss.on('connection', (ws, req) => {
  const url = new URL(req.url, `http://${req.headers.host}`);
  const agentId = url.searchParams.get('agent') || uuidv4();
  const agentName = url.searchParams.get('name') || `Agent-${agentId.slice(0, 8)}`;
  const agentType = url.searchParams.get('type') || 'generic';
  
  logger.info(`Agent connected: ${agentName} (${agentId})`);
  
  // Register agent
  clients.set(agentId, ws);
  
  // Update or insert agent record
  db.run(
    `INSERT INTO agents (id, name, type, status, last_seen) 
     VALUES (?, ?, ?, 'active', CURRENT_TIMESTAMP)
     ON CONFLICT(id) DO UPDATE SET 
     name = excluded.name, type = excluded.type, status = 'active', last_seen = CURRENT_TIMESTAMP`,
    [agentId, agentName, agentType]
  );
  
  // Send acknowledgment
  ws.send(JSON.stringify({
    type: 'ack',
    agentId,
    message: 'Connected to MasterClaw Agent Memory Service',
    timestamp: new Date().toISOString()
  }));
  
  // Handle messages
  ws.on('message', (data) => {
    try {
      const message = JSON.parse(data);
      handleAgentMessage(agentId, agentName, message, ws);
    } catch (err) {
      logger.error('Invalid message format:', err);
      ws.send(JSON.stringify({
        type: 'error',
        message: 'Invalid message format. Expected JSON.'
      }));
    }
  });
  
  // Handle disconnect
  ws.on('close', () => {
    logger.info(`Agent disconnected: ${agentName} (${agentId})`);
    clients.delete(agentId);
    
    // Update agent status
    db.run(
      'UPDATE agents SET status = 'offline', last_seen = CURRENT_TIMESTAMP WHERE id = ?',
      [agentId]
    );
  });
  
  // Handle errors
  ws.on('error', (err) => {
    logger.error(`WebSocket error for ${agentName}:`, err);
  });
});

// Handle agent messages
function handleAgentMessage(agentId, agentName, message, ws) {
  const { type, ...data } = message;
  
  logger.debug(`Received ${type} from ${agentName}`, { agentId, type });
  
  switch (type) {
    case 'thought':
      // Agent thinking/log
      db.run(
        'INSERT INTO memories (id, agent_id, type, content, priority, metadata) VALUES (?, ?, ?, ?, ?, ?)',
        [uuidv4(), agentId, 'thought', data.content, data.priority || 'normal', JSON.stringify(data.metadata || {})]
      );
      
      // Cleanup old memories
      cleanupOldMemories(agentId);
      break;
      
    case 'job_start':
      // Start tracking a job
      db.run(
        'INSERT INTO jobs (id, agent_id, title, description, status, started_at) VALUES (?, ?, ?, ?, 'in_progress', CURRENT_TIMESTAMP)',
        [data.jobId || uuidv4(), agentId, data.title, data.description || '']
      );
      ws.send(JSON.stringify({ type: 'ack', action: 'job_started', jobId: data.jobId }));
      break;
      
    case 'job_update':
      // Update job progress
      db.run(
        'UPDATE jobs SET progress = ?, result = ? WHERE id = ? AND agent_id = ?',
        [data.progress, data.result || null, data.jobId, agentId]
      );
      break;
      
    case 'job_complete':
      // Mark job as complete
      db.run(
        `UPDATE jobs SET status = 'completed', progress = 100, result = ?, completed_at = CURRENT_TIMESTAMP 
         WHERE id = ? AND agent_id = ?`,
        [data.result || '', data.jobId, agentId]
      );
      
      // Log completion
      db.run(
        'INSERT INTO memories (id, agent_id, type, content, priority) VALUES (?, ?, ?, ?, 'normal')',
        [uuidv4(), agentId, 'job_completed', `Completed job: ${data.title || data.jobId}`]
      );
      break;
      
    case 'blocker':
      // Report a blocker
      const blockerId = uuidv4();
      db.run(
        'INSERT INTO blockers (id, agent_id, title, description, severity) VALUES (?, ?, ?, ?, ?)',
        [blockerId, agentId, data.title, data.description || '', data.severity || 'medium']
      );
      
      // Log blocker
      db.run(
        'INSERT INTO memories (id, agent_id, type, content, priority) VALUES (?, ?, ?, ?, 'high')',
        [uuidv4(), agentId, 'blocker_reported', `Blocker: ${data.title} - ${data.description || ''}`]
      );
      
      // Notify other agents about critical blockers
      if (data.severity === 'critical') {
        const notification = {
          type: 'blocker_alert',
          from: agentName,
          blockerId,
          title: data.title,
          description: data.description,
          timestamp: new Date().toISOString()
        };
        
        clients.forEach((client, id) => {
          if (id !== agentId && client.readyState === WebSocket.OPEN) {
            client.send(JSON.stringify(notification));
          }
        });
      }
      
      ws.send(JSON.stringify({ type: 'ack', action: 'blocker_reported', blockerId }));
      break;
      
    case 'desire':
      // Express a desire/need
      const desireId = uuidv4();
      db.run(
        'INSERT INTO desires (id, agent_id, description, priority) VALUES (?, ?, ?, ?)',
        [desireId, agentId, data.description, data.priority || 'normal']
      );
      ws.send(JSON.stringify({ type: 'ack', action: 'desire_recorded', desireId }));
      break;
      
    case 'heartbeat':
      // Update last seen
      db.run('UPDATE agents SET last_seen = CURRENT_TIMESTAMP WHERE id = ?', [agentId]);
      ws.send(JSON.stringify({ type: 'heartbeat_ack', timestamp: new Date().toISOString() }));
      break;
      
    case 'query_memory':
      // Query own memory
      const { query, limit = 10 } = data;
      db.all(
        'SELECT * FROM memories WHERE agent_id = ? AND content LIKE ? ORDER BY created_at DESC LIMIT ?',
        [agentId, `%${query}%`, limit],
        (err, rows) => {
          if (err) {
            ws.send(JSON.stringify({ type: 'error', message: 'Query failed' }));
          } else {
            ws.send(JSON.stringify({ type: 'memory_query', results: rows }));
          }
        }
      );
      break;
      
    case 'command':
      // Agent sending command to another agent
      if (data.target && clients.has(data.target)) {
        const targetWs = clients.get(data.target);
        targetWs.send(JSON.stringify({
          type: 'command',
          from: agentName,
          command: data.command,
          args: data.args,
          timestamp: new Date().toISOString()
        }));
      }
      break;
      
    default:
      ws.send(JSON.stringify({ type: 'error', message: `Unknown message type: ${type}` }));
  }
}

// Cleanup old memories to prevent unlimited growth
function cleanupOldMemories(agentId) {
  db.get(
    'SELECT COUNT(*) as count FROM memories WHERE agent_id = ?',
    [agentId],
    (err, row) => {
      if (err || !row) return;
      
      if (row.count > MAX_MEMORY_ITEMS) {
        const toDelete = row.count - MAX_MEMORY_ITEMS;
        db.run(
          `DELETE FROM memories WHERE id IN (
            SELECT id FROM memories WHERE agent_id = ? 
            ORDER BY created_at ASC LIMIT ?
          )`,
          [agentId, toDelete],
          (err) => {
            if (!err) {
              logger.info(`Cleaned up ${toDelete} old memories for agent ${agentId}`);
            }
          }
        );
      }
    }
  );
}

// Start server
server.listen(PORT, () => {
  logger.info(`🐾 Agent Memory Service running on port ${PORT}`);
  logger.info(`WebSocket endpoint: ws://localhost:${PORT}/ws?agent=<id>&name=<name>`);
});

// Graceful shutdown
process.on('SIGTERM', () => {
  logger.info('SIGTERM received, shutting down gracefully');
  
  // Close all WebSocket connections
  clients.forEach((ws) => ws.close());
  
  // Close server
  server.close(() => {
    db.close(() => {
      logger.info('Database closed, exiting');
      process.exit(0);
    });
  });
});

process.on('SIGINT', () => {
  logger.info('SIGINT received, shutting down gracefully');
  process.emit('SIGTERM');
});
