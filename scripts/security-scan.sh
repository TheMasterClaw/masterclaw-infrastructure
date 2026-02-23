#!/bin/bash
# security-scan.sh - Security scanning for MasterClaw infrastructure
# Uses Trivy to scan Docker images for vulnerabilities

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Severity threshold (exit with error if vulnerabilities at this level or higher found)
SEVERITY_THRESHOLD="${SEVERITY_THRESHOLD:-HIGH}"

# Output format: table, json, sarif
OUTPUT_FORMAT="${OUTPUT_FORMAT:-table}"

# Scan results directory
SCAN_DIR="${SCAN_DIR:-$PROJECT_DIR/scans}"

show_help() {
    echo "Security Scanner for MasterClaw Infrastructure"
    echo ""
    echo "Usage: $0 [command] [options]"
    echo ""
    echo "Commands:"
    echo "  all              Scan all MasterClaw images (default)"
    echo "  image <name>     Scan specific image"
    echo "  fs               Scan filesystem for secrets and misconfigurations"
    echo "  config           Scan Docker compose for misconfigurations"
    echo "  report           Generate full security report"
    echo ""
    echo "Options:"
    echo "  -s, --severity   Minimum severity (LOW, MEDIUM, HIGH, CRITICAL)"
    echo "  -f, --format     Output format (table, json, sarif)"
    echo "  -o, --output     Output file path"
    echo "  -h, --help       Show this help"
    echo ""
    echo "Examples:"
    echo "  $0 all                              # Scan all images"
    echo "  $0 image mc-backend                 # Scan specific container"
    echo "  $0 all -s CRITICAL                  # Only critical vulnerabilities"
    echo "  $0 all -f sarif -o scan.sarif       # SARIF output for GitHub"
}

# Check if Trivy is installed
check_trivy() {
    if ! command -v trivy &> /dev/null; then
        echo -e "${YELLOW}Trivy not found. Installing...${NC}"
        install_trivy
    fi
}

# Install Trivy
install_trivy() {
    if command -v apt-get &> /dev/null; then
        # Debian/Ubuntu
        sudo apt-get update
        sudo apt-get install -y wget apt-transport-https gnupg lsb-release
        wget -qO - https://aquasecurity.github.io/trivy-repo/deb/public.key | sudo apt-key add -
        echo "deb https://aquasecurity.github.io/trivy-repo/deb $(lsb_release -sc) main" | sudo tee /etc/apt/sources.list.d/trivy.list
        sudo apt-get update
        sudo apt-get install -y trivy
    elif command -v yum &> /dev/null; then
        # RHEL/CentOS
        sudo yum install -y wget
        wget -qO - https://aquasecurity.github.io/trivy-repo/rpm/public.key | sudo rpm --import -
        cat << EOF | sudo tee /etc/yum.repos.d/trivy.repo
[trivy]
name=Aqua Security Trivy
baseurl=https://aquasecurity.github.io/trivy-repo/rpm/releases/\$basearch/
enabled=1
gpgcheck=1
gpgkey=https://aquasecurity.github.io/trivy-repo/rpm/public.key
EOF
        sudo yum install -y trivy
    else
        # Try to install via curl
        curl -sfL https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh | sudo sh -s -- -b /usr/local/bin
    fi
    
    echo -e "${GREEN}✅ Trivy installed successfully${NC}"
}

# Scan a specific image
scan_image() {
    local image="$1"
    local output_file="$2"
    
    echo -e "${BLUE}🔍 Scanning image: $image${NC}"
    
    local trivy_args="--severity $SEVERITY_THRESHOLD --format $OUTPUT_FORMAT"
    
    if [ -n "$output_file" ]; then
        trivy_args="$trivy_args --output $output_file"
    fi
    
    if trivy image $trivy_args "$image"; then
        echo -e "${GREEN}✅ $image passed security scan${NC}"
        return 0
    else
        echo -e "${RED}❌ $image has vulnerabilities${NC}"
        return 1
    fi
}

# Scan all MasterClaw images
scan_all_images() {
    mkdir -p "$SCAN_DIR"
    local date_stamp=$(date +%Y%m%d_%H%M%S)
    local failed=0
    
    echo -e "${BLUE}🐾 MasterClaw Security Scan${NC}"
    echo "=========================="
    echo "Severity threshold: $SEVERITY_THRESHOLD"
    echo "Output format: $OUTPUT_FORMAT"
    echo ""
    
    # Get list of MasterClaw containers
    local containers=$(docker ps --filter "name=mc-" --format "{{.Names}}" 2>/dev/null || echo "")
    
    if [ -z "$containers" ]; then
        echo -e "${YELLOW}⚠️  No running MasterClaw containers found${NC}"
        echo "Scanning images from docker-compose.yml instead..."
        
        # Scan images defined in compose
        scan_compose_images
        return $?
    fi
    
    for container in $containers; do
        local image=$(docker inspect --format='{{.Config.Image}}' "$container")
        local output_file="$SCAN_DIR/${container}_${date_stamp}.txt"
        
        if ! scan_image "$image" "$output_file"; then
            ((failed++))
        fi
        echo ""
    done
    
    # Summary
    echo "=========================="
    if [ $failed -eq 0 ]; then
        echo -e "${GREEN}✅ All images passed security scan${NC}"
        return 0
    else
        echo -e "${RED}❌ $failed image(s) failed security scan${NC}"
        echo -e "${YELLOW}📄 Detailed reports saved to: $SCAN_DIR${NC}"
        return 1
    fi
}

# Scan images from docker-compose.yml
scan_compose_images() {
    cd "$PROJECT_DIR"
    local date_stamp=$(date +%Y%m%d_%H%M%S)
    local failed=0
    
    # Extract image names from docker-compose.yml
    local images=$(docker-compose config 2>/dev/null | grep "image:" | awk '{print $2}' | sort -u || echo "")
    
    if [ -z "$images" ]; then
        echo -e "${RED}❌ Could not extract images from docker-compose.yml${NC}"
        return 1
    fi
    
    for image in $images; do
        # Skip images that are built locally
        if [[ "$image" == "*" ]]; then
            continue
        fi
        
        local safe_name=$(echo "$image" | tr '/:' '_')
        local output_file="$SCAN_DIR/${safe_name}_${date_stamp}.txt"
        
        if ! scan_image "$image" "$output_file"; then
            ((failed++))
        fi
        echo ""
    done
    
    if [ $failed -eq 0 ]; then
        echo -e "${GREEN}✅ All images passed security scan${NC}"
        return 0
    else
        echo -e "${RED}❌ $failed image(s) failed security scan${NC}"
        return 1
    fi
}

# Scan filesystem
scan_filesystem() {
    echo -e "${BLUE}🔍 Scanning filesystem...${NC}"
    
    mkdir -p "$SCAN_DIR"
    local output_file="$SCAN_DIR/fs_scan_$(date +%Y%m%d_%H%M%S).txt"
    
    trivy fs \
        --severity "$SEVERITY_THRESHOLD" \
        --format "$OUTPUT_FORMAT" \
        --scanners vuln,secret,config \
        --output "$output_file" \
        "$PROJECT_DIR"
    
    if [ $? -eq 0 ]; then
        echo -e "${GREEN}✅ Filesystem scan complete${NC}"
        echo -e "${BLUE}📄 Report saved to: $output_file${NC}"
    else
        echo -e "${YELLOW}⚠️  Filesystem scan found issues${NC}"
        echo -e "${BLUE}📄 Report saved to: $output_file${NC}"
    fi
}

# Scan Docker configuration
scan_config() {
    echo -e "${BLUE}🔍 Scanning Docker configuration...${NC}"
    
    mkdir -p "$SCAN_DIR"
    local output_file="$SCAN_DIR/config_scan_$(date +%Y%m%d_%H%M%S).txt"
    
    trivy config \
        --severity "$SEVERITY_THRESHOLD" \
        --format "$OUTPUT_FORMAT" \
        --output "$output_file" \
        "$PROJECT_DIR"
    
    if [ $? -eq 0 ]; then
        echo -e "${GREEN}✅ Configuration scan complete${NC}"
        echo -e "${BLUE}📄 Report saved to: $output_file${NC}"
    else
        echo -e "${YELLOW}⚠️  Configuration scan found issues${NC}"
        echo -e "${BLUE}📄 Report saved to: $output_file${NC}"
    fi
}

# Generate full security report
generate_report() {
    echo -e "${BLUE}📊 Generating full security report...${NC}"
    
    local date_stamp=$(date +%Y%m%d_%H%M%S)
    local report_dir="$SCAN_DIR/report_$date_stamp"
    mkdir -p "$report_dir"
    
    # Scan images
    OUTPUT_FORMAT="json" scan_all_images > "$report_dir/images.json" 2>&1 || true
    
    # Scan filesystem
    trivy fs --format json --scanners vuln,secret,config -o "$report_dir/filesystem.json" "$PROJECT_DIR" || true
    
    # Scan config
    trivy config --format json -o "$report_dir/config.json" "$PROJECT_DIR" || true
    
    # Generate summary report
    cat > "$report_dir/summary.md" << EOF
# MasterClaw Security Report

Generated: $(date)
Severity Threshold: $SEVERITY_THRESHOLD

## Scans Performed

- [x] Docker Images
- [x] Filesystem (secrets, vulnerabilities, misconfigurations)
- [x] Docker Compose Configuration

## Results

See JSON files in this directory for detailed findings.

### Files

- \`images.json\` - Docker image vulnerability scan results
- \`filesystem.json\` - Filesystem scan results
- \`config.json\` - Configuration scan results

## Recommendations

1. Review all HIGH and CRITICAL vulnerabilities
2. Update base images regularly
3. Run scans as part of CI/CD pipeline
4. Set up automated scanning with scheduled GitHub Actions

---
Generated by MasterClaw Security Scanner
EOF

    echo -e "${GREEN}✅ Report generated: $report_dir${NC}"
}

# Parse arguments
COMMAND="${1:-all}"
shift || true

while [[ $# -gt 0 ]]; do
    case $1 in
        -s|--severity)
            SEVERITY_THRESHOLD="$2"
            shift 2
            ;;
        -f|--format)
            OUTPUT_FORMAT="$2"
            shift 2
            ;;
        -o|--output)
            OUTPUT_FILE="$2"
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

# Main execution
check_trivy

case $COMMAND in
    all)
        scan_all_images
        ;;
    image)
        if [ -z "$1" ]; then
            echo -e "${RED}❌ Image name required${NC}"
            show_help
            exit 1
        fi
        scan_image "$1" "$OUTPUT_FILE"
        ;;
    fs|filesystem)
        scan_filesystem
        ;;
    config)
        scan_config
        ;;
    report)
        generate_report
        ;;
    help|-h|--help)
        show_help
        exit 0
        ;;
    *)
        echo -e "${RED}❌ Unknown command: $COMMAND${NC}"
        show_help
        exit 1
        ;;
esac
