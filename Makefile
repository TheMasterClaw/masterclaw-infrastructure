.PHONY: help install dev prod stop logs logs-status logs-clean status backup restore test clean monitor ssl-check agent-memory cost security

# Default target
help:
	@echo "🐾 MasterClaw Makefile"
	@echo "======================"
	@echo ""
	@echo "Setup:"
	@echo "  make install    - Install MasterClaw on this server"
	@echo "  make dev        - Start development environment"
	@echo "  make prod       - Deploy production stack"
	@echo ""
	@echo "Operations:"
	@echo "  make stop       - Stop all services"
	@echo "  make logs       - View logs (use ARGS=\"-f\" to follow)"
	@echo "  make logs-status - Show log sizes and rotation status"
	@echo "  make logs-clean  - Clean up all container logs"
	@echo "  make status     - Check service status"
	@echo "  make backup     - Create backup"
	@echo "  make restore    - Restore from backup"
	@echo "  make test       - Run tests"
	@echo ""
	@echo "Agents & Memory:"
	@echo "  make agent-memory     - Start agent memory service"
	@echo "  make agent-memory-stop - Stop agent memory service"
	@echo ""
	@echo "Cost & Optimization:"
	@echo "  make cost-status      - Show current resource costs"
	@echo "  make cost-estimate    - Estimate monthly costs"
	@echo "  make cost-optimize    - Find optimization opportunities"
	@echo ""
	@echo "Security:"
	@echo "  make security-scan    - Run security scans"
	@echo "  make ssl-check        - Check SSL certificate expiration"
	@echo ""
	@echo "Maintenance:"
	@echo "  make update     - Pull latest images"
	@echo "  make migrate    - Run database migrations"
	@echo "  make clean      - Remove containers and volumes"
	@echo "  make uninstall  - Remove MasterClaw completely"

# Installation
install:
	@echo "🔧 Installing MasterClaw..."
	@sudo ./scripts/install.sh

# Development environment
dev:
	@echo "🚀 Starting development environment..."
	@docker-compose -f docker-compose.dev.yml up -d
	@echo "✅ Dev environment running!"
	@echo "  Backend: http://localhost:3001"
	@echo "  Core: http://localhost:8000"

# Production deployment
prod:
	@echo "🚀 Deploying production stack..."
	@./scripts/deploy.sh

# Stop services
stop:
	@echo "🛑 Stopping services..."
	@docker-compose down

# View logs
logs:
	@docker-compose logs $(ARGS)

# Log status
logs-status:
	@./scripts/logs.sh status

# Clean logs
logs-clean:
	@./scripts/logs.sh clean

# Check status
status:
	@./scripts/health-check.sh

# Backup
backup:
	@./scripts/backup.sh

# Restore
restore:
	@./scripts/restore.sh

# Run tests
test:
	@./scripts/test.sh

# Update images
update:
	@echo "📥 Pulling latest images..."
	@docker-compose pull
	@docker-compose up -d

# Database migration
migrate:
	@./scripts/migrate.sh

# Clean up
clean:
	@echo "🧹 Cleaning up..."
	@docker-compose down -v --remove-orphans
	@docker system prune -f

# Uninstall
uninstall:
	@sudo ./scripts/uninstall.sh

# Monitoring stack
monitor:
	@echo "📊 Starting monitoring stack..."
	@docker-compose -f docker-compose.yml -f docker-compose.monitoring.yml up -d
	@echo "✅ Monitoring running!"
	@echo "  Prometheus: http://localhost:9090"
	@echo "  Grafana: http://localhost:3003"
	@echo "  Loki: http://localhost:3100"

# Query logs via Loki
logs-query:
	@echo "📜 Querying logs via Loki..."
	@./scripts/logs-query.sh $(ARGS)

# Check SSL certificates
ssl-check:
	@./scripts/ssl-cert-check.sh check

# Agent Memory Service
agent-memory:
	@echo "🧠 Starting Agent Memory Service..."
	@docker-compose -f docker-compose.yml -f docker-compose.agent-memory.yml up -d
	@echo "✅ Agent Memory Service running!"
	@echo "  API:       https://agents.${DOMAIN:-localhost}"
	@echo "  WebSocket: wss://agents.${DOMAIN:-localhost}/ws"
	@echo "  Dashboard: https://agent-dash.${DOMAIN:-localhost}"

agent-memory-stop:
	@echo "🛑 Stopping Agent Memory Service..."
	@docker-compose -f docker-compose.yml -f docker-compose.agent-memory.yml down

# Cost Monitoring
cost-status:
	@./scripts/cost-monitor.sh status

cost-estimate:
	@./scripts/cost-monitor.sh estimate

cost-optimize:
	@./scripts/cost-monitor.sh optimize

# Security
security-scan:
	@echo "🔒 Running security scans..."
	@echo "Note: Run 'gh workflow run security.yml' for full CI/CD scan"
	@./scripts/security-scan.sh 2>/dev/null || echo "Install security tools: npm install -g @cyclonedx/cyclonedx-npm"
