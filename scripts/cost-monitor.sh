#!/bin/bash
# cost-monitor.sh - Monitor and estimate Docker/cloud infrastructure costs
# Helps optimize spending by identifying resource hogs and unused containers

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Pricing (adjust based on your cloud provider)
# AWS EC2 t3.medium equivalent: ~$0.0416/hour = ~$30/month
CPU_COST_PER_HOUR=0.02      # Per vCPU hour
MEMORY_COST_PER_GB=0.005    # Per GB hour
STORAGE_COST_PER_GB=0.10    # Per GB month
NETWORK_COST_PER_GB=0.09    # Per GB transferred

# Output format
OUTPUT_FORMAT="table"
REPORT_FILE=""

show_help() {
    cat << EOF
Usage: $0 [command] [options]

Commands:
  status          Show current resource usage and costs (default)
  estimate        Estimate monthly costs based on current usage
  optimize        Identify optimization opportunities
  report          Generate detailed cost report
  compare         Compare with previous report

Options:
  -o, --output    Output format: table, json, csv (default: table)
  -f, --file      Save report to file
  -d, --days      Number of days for historical analysis (default: 7)
  -h, --help      Show this help

Examples:
  $0 status                           # Quick status check
  $0 estimate                         # Monthly cost estimate
  $0 optimize                         # Find savings
  $0 report -o json -f costs.json     # JSON report
EOF
}

# Get container resource usage
get_container_stats() {
    docker stats --no-stream --format "table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}\t{{.BlockIO}}" 2>/dev/null | tail -n +2 || echo ""
}

# Parse CPU percentage from Docker stats
parse_cpu() {
    local cpu_str="$1"
    echo "$cpu_str" | sed 's/%//' | awk '{printf "%.2f", $1}'
}

# Parse memory usage
parse_memory() {
    local mem_str="$1"
    # Extract MiB or GiB value
    local value=$(echo "$mem_str" | grep -oE '[0-9.]+[MG]iB' | head -1)
    if [[ "$value" == *"GiB"* ]]; then
        echo "$value" | sed 's/GiB//' | awk '{printf "%.2f", $1 * 1024}'
    else
        echo "$value" | sed 's/MiB//' | awk '{printf "%.2f", $1}'
    fi
}

# Parse network I/O
parse_network() {
    local net_str="$1"
    # Try to extract MB or GB values
    local value=$(echo "$net_str" | grep -oE '[0-9.]+[MG]iB' | head -1)
    if [[ "$value" == *"GiB"* ]]; then
        echo "$value" | sed 's/GiB//' | awk '{printf "%.2f", $1 * 1024}'
    else
        echo "$value" | sed 's/MiB//' | awk '{printf "%.2f", $1}'
    fi
}

# Calculate costs
calculate_costs() {
    local cpu_hours="$1"
    local memory_gb_hours="$2"
    local storage_gb="$3"
    local network_gb="$4"
    
    local cpu_cost=$(echo "$cpu_hours * $CPU_COST_PER_HOUR" | bc -l 2>/dev/null || echo "0")
    local mem_cost=$(echo "$memory_gb_hours * $MEMORY_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    local storage_cost=$(echo "$storage_gb * $STORAGE_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    local network_cost=$(echo "$network_gb * $NETWORK_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    
    local total=$(echo "$cpu_cost + $mem_cost + $storage_cost + $network_cost" | bc -l 2>/dev/null || echo "0")
    
    printf "%.4f\t%.4f\t%.4f\t%.4f\t%.4f" "$cpu_cost" "$mem_cost" "$storage_cost" "$network_cost" "$total"
}

# Show current status
show_status() {
    echo -e "${BLUE}💰 MasterClaw Cost Monitor${NC}"
    echo "=========================="
    echo ""
    
    # Check if Docker is running
    if ! docker info > /dev/null 2>&1; then
        echo -e "${RED}❌ Docker is not running${NC}"
        exit 1
    fi
    
    # Get running containers
    local containers=$(docker ps --format "{{.Names}}" 2>/dev/null)
    local container_count=$(echo "$containers" | grep -c "^mc-" || echo "0")
    
    echo -e "Running MasterClaw containers: ${GREEN}${container_count}${NC}"
    echo ""
    
    # Get resource stats
    echo "📊 Current Resource Usage:"
    echo ""
    printf "${CYAN}%-25s %10s %15s %20s %12s${NC}\n" "CONTAINER" "CPU %" "MEMORY" "NETWORK I/O" "EST. $/MO"
    echo "───────────────────────────────────────────────────────────────────────────────────"
    
    local total_monthly=0
    
    docker stats --no-stream --format "{{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}" 2>/dev/null | while read line; do
        local name=$(echo "$line" | awk '{print $1}')
        
        # Only show MasterClaw containers
        if [[ "$name" == mc-* ]]; then
            local cpu=$(echo "$line" | awk '{print $2}')
            local mem=$(echo "$line" | awk '{print $3}')
            local net=$(echo "$line" | awk '{print $5}')
            
            # Estimate monthly cost based on current usage
            # Assuming 24/7 operation with similar load
            local cpu_val=$(parse_cpu "$cpu")
            local mem_val=$(parse_memory "$mem")
            local mem_gb=$(echo "$mem_val / 1024" | bc -l 2>/dev/null || echo "0")
            
            # Rough monthly estimate: (CPU% * vCPUs * hours + Memory GB * hours) * rates
            local monthly=$(echo "scale=4; ($cpu_val/100 * 2 * 730 * $CPU_COST_PER_HOUR) + ($mem_gb * 730 * $MEMORY_COST_PER_GB)" | bc -l 2>/dev/null || echo "0")
            total_monthly=$(echo "$total_monthly + $monthly" | bc -l 2>/dev/null || echo "0")
            
            printf "%-25s %10s %15s %20s $%8.2f\n" "$name" "$cpu" "$mem" "$net" "$monthly"
        fi
    done
    
    echo "───────────────────────────────────────────────────────────────────────────────────"
    
    # Disk usage
    echo ""
    echo "💾 Disk Usage:"
    echo ""
    
    if [ -d "$PROJECT_DIR/data" ]; then
        local data_size=$(du -sh "$PROJECT_DIR/data" 2>/dev/null | cut -f1)
        local data_mb=$(du -sm "$PROJECT_DIR/data" 2>/dev/null | cut -f1)
        local storage_cost=$(echo "scale=2; $data_mb / 1024 * $STORAGE_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
        
        echo "  Data directory: $data_size"
        echo "  Estimated storage cost: $${storage_cost}/month"
    fi
    
    # Docker volumes
    local volume_size=$(docker system df -v 2>/dev/null | grep -A 100 "VOLUME NAME" | grep "mc-" | awk '{sum+=$3} END {printf "%.0f", sum/1048576}' || echo "0")
    if [ "$volume_size" -gt 0 ]; then
        local vol_cost=$(echo "scale=2; $volume_size / 1024 * $STORAGE_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
        echo "  Docker volumes: ${volume_size}MB"
        echo "  Volume storage cost: $${vol_cost}/month"
    fi
    
    echo ""
    echo -e "${YELLOW}💡 Tip: Run '$0 optimize' to find cost-saving opportunities${NC}"
}

# Estimate monthly costs
estimate_monthly() {
    echo -e "${BLUE}📈 Monthly Cost Estimate${NC}"
    echo "========================"
    echo ""
    
    # Base infrastructure costs
    echo "Base Infrastructure:"
    echo ""
    
    # Count services
    local services=$(docker-compose -f "$PROJECT_DIR/docker-compose.yml" config --services 2>/dev/null | wc -l)
    local cpu_estimate=$((services * 0.5))  # Assume 0.5 vCPU per service average
    local mem_estimate=$((services * 512))  # Assume 512MB per service average
    local mem_gb=$(echo "scale=2; $mem_estimate / 1024" | bc -l 2>/dev/null || echo "0")
    
    # 730 hours per month
    local cpu_cost=$(echo "scale=2; $cpu_estimate * 730 * $CPU_COST_PER_HOUR" | bc -l 2>/dev/null || echo "0")
    local mem_cost=$(echo "scale=2; $mem_gb * 730 * $MEMORY_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    
    printf "  %-30s: $%8.2f\n" "Compute (CPU)" "$cpu_cost"
    printf "  %-30s: $%8.2f\n" "Memory" "$mem_cost"
    
    # Storage
    local storage_gb=20  # Assume 20GB base
    local storage_cost=$(echo "scale=2; $storage_gb * $STORAGE_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    printf "  %-30s: $%8.2f\n" "Storage (~20GB)" "$storage_cost"
    
    # Network
    local network_gb=100  # Assume 100GB/month
    local network_cost=$(echo "scale=2; $network_gb * $NETWORK_COST_PER_GB" | bc -l 2>/dev/null || echo "0")
    printf "  %-30s: $%8.2f\n" "Network (~100GB)" "$network_cost"
    
    local total=$(echo "$cpu_cost + $mem_cost + $storage_cost + $network_cost" | bc -l 2>/dev/null || echo "0")
    
    echo ""
    echo "─────────────────────────────────────────"
    printf "  ${GREEN}%-30s: $%8.2f${NC}\n" "ESTIMATED MONTHLY TOTAL" "$total"
    echo ""
    
    echo "💡 Cost Optimization Tips:"
    echo "  1. Use spot/preemptible instances for non-critical services"
    echo "  2. Enable log rotation to reduce storage costs"
    echo "  3. Right-size your containers (check actual usage)"
    echo "  4. Consider CDN for static assets"
    echo "  5. Use reserved instances for predictable workloads"
}

# Find optimization opportunities
find_optimizations() {
    echo -e "${BLUE}🔍 Cost Optimization Opportunities${NC}"
    echo "==================================="
    echo ""
    
    local found=0
    
    # Check for high CPU usage
    echo "Checking for resource optimization opportunities..."
    echo ""
    
    # Check for unused containers
    local stopped=$(docker ps -a --filter "status=exited" --filter "name=mc-" --format "{{.Names}}" 2>/dev/null)
    if [ -n "$stopped" ]; then
        local count=$(echo "$stopped" | wc -l)
        echo -e "${YELLOW}⚠️  Found ${count} stopped MasterClaw containers:${NC}"
        echo "$stopped" | while read name; do
            local size=$(docker inspect -f '{{.SizeRootFs}}' "$name" 2>/dev/null | awk '{printf "%.0f", $1/1048576}' || echo "0")
            echo "   - $name (~${size}MB)"
        done
        echo "   Run 'docker container prune' to remove (potential savings: disk space)"
        echo ""
        found=$((found + 1))
    fi
    
    # Check for unused images
    local dangling=$(docker images --filter "dangling=true" --format "{{.Repository}}:{{.Tag}}" 2>/dev/null | wc -l)
    if [ "$dangling" -gt 0 ]; then
        echo -e "${YELLOW}⚠️  Found ${dangling} dangling (unused) images${NC}"
        echo "   Run 'docker image prune' to remove"
        echo ""
        found=$((found + 1))
    fi
    
    # Check for unused volumes
    local unused_volumes=$(docker volume ls -qf dangling=true 2>/dev/null | wc -l)
    if [ "$unused_volumes" -gt 0 ]; then
        echo -e "${YELLOW}⚠️  Found ${unused_volumes} unused volumes${NC}"
        echo "   Run 'docker volume prune' to remove"
        echo ""
        found=$((found + 1))
    fi
    
    # Check log sizes
    if [ -d "/var/lib/docker/containers" ]; then
        local log_size=$(find /var/lib/docker/containers -name "*.log" -exec stat -c%s {} + 2>/dev/null | awk '{sum+=$1} END {printf "%.0f", sum/1048576}' || echo "0")
        if [ "$log_size" -gt 1000 ]; then
            local log_gb=$(echo "scale=1; $log_size / 1024" | bc -l 2>/dev/null || echo "$log_size")
            echo -e "${YELLOW}⚠️  Large container logs detected: ~${log_gb}GB${NC}"
            echo "   Run 'make logs-clean' to clean up"
            echo ""
            found=$((found + 1))
        fi
    fi
    
    # Check if monitoring stack is running (it uses more resources)
    local monitoring=$(docker ps --filter "name=mc-prometheus\|mc-grafana\|mc-loki" --format "{{.Names}}" 2>/dev/null | wc -l)
    if [ "$monitoring" -gt 0 ]; then
        echo -e "${CYAN}ℹ️  Monitoring stack is running (${monitoring} containers)${NC}"
        echo "   These add ~$15-20/month but provide essential visibility"
        echo "   Disable with: docker-compose -f docker-compose.monitoring.yml down"
        echo ""
    fi
    
    # Right-sizing recommendations
    echo "Right-sizing Recommendations:"
    echo ""
    
    docker stats --no-stream --format "{{.Name}}\t{{.CPUPerc}}\t{{.MemPerc}}" 2>/dev/null | while read line; do
        local name=$(echo "$line" | awk '{print $1}')
        if [[ "$name" == mc-* ]]; then
            local cpu=$(echo "$line" | awk '{print $2}' | sed 's/%//')
            local mem=$(echo "$line" | awk '{print $3}' | sed 's/%//')
            
            # Very low usage recommendations
            if (( $(echo "$cpu < 1.0" | bc -l 2>/dev/null || echo "0") )); then
                echo "  🟡 $name: Very low CPU usage (${cpu}%) - consider reducing CPU limits"
            fi
            
            # High usage warnings
            if (( $(echo "$cpu > 80" | bc -l 2>/dev/null || echo "0") )); then
                echo "  🔴 $name: High CPU usage (${cpu}%) - consider scaling up"
            fi
        fi
    done
    
    echo ""
    
    if [ $found -eq 0 ]; then
        echo -e "${GREEN}✅ No major optimization issues found!${NC}"
    else
        echo -e "${YELLOW}💰 Potential monthly savings: $5-50+ depending on your provider${NC}"
    fi
}

# Generate report
generate_report() {
    local days="${1:-7}"
    
    echo -e "${BLUE}📊 Generating Cost Report (last ${days} days)${NC}"
    echo ""
    
    local report_data=""
    
    if [ "$OUTPUT_FORMAT" == "json" ]; then
        report_data=$(cat << EOF
{
  "generated_at": "$(date -Iseconds)",
  "period_days": $days,
  "containers": [
EOF
)
        # Add container data
        local first=true
        docker ps --format "{{.Names}}" 2>/dev/null | while read name; do
            if [[ "$name" == mc-* ]]; then
                [ "$first" == true ] && first=false || report_data+=","
                local stats=$(docker stats --no-stream --format "{{.CPUPerc}}\t{{.MemUsage}}" "$name" 2>/dev/null)
                report_data+=$(cat << EOF
    {
      "name": "$name",
      "cpu": "$(echo "$stats" | awk '{print $1}')",
      "memory": "$(echo "$stats" | awk '{print $2}')"
    }
EOF
)
            fi
        done
        
        report_data+="
  ]
}"
    else
        # Table format
        report_data=$(show_status 2>&1)
    fi
    
    if [ -n "$REPORT_FILE" ]; then
        echo "$report_data" > "$REPORT_FILE"
        echo -e "${GREEN}✅ Report saved to: $REPORT_FILE${NC}"
    else
        echo "$report_data"
    fi
}

# Main command handler
COMMAND="${1:-status}"
shift || true

# Parse arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -o|--output)
            OUTPUT_FORMAT="$2"
            shift 2
            ;;
        -f|--file)
            REPORT_FILE="$2"
            shift 2
            ;;
        -d|--days)
            DAYS="$2"
            shift 2
            ;;
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            show_help
            exit 1
            ;;
    esac
done

# Execute command
case $COMMAND in
    status)
        show_status
        ;;
    estimate)
        estimate_monthly
        ;;
    optimize)
        find_optimizations
        ;;
    report)
        generate_report "${DAYS:-7}"
        ;;
    *)
        echo "Unknown command: $COMMAND"
        show_help
        exit 1
        ;;
esac
