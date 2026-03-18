#!/bin/bash
#
# lockly_card_writer.sh
# Writes the Lockly Sector 0 Key A and Sector 15 access bits
# to generic MIFARE Classic 1K cards so they can be enrolled
# via the Lockly Home app.
#
# Usage: ./lockly_card_writer.sh [count]
#   count = number of cards to program (default: 1)
#
# Requirements:
#   - Proxmark3 with Iceman firmware
#   - pm3 client in path specified below
#

# --- Configuration ---
LOCKLY_KEY_A="FB5F52DEB87A"
SECTOR0_TRAILER="${LOCKLY_KEY_A}FF078069FFFFFFFFFFFF"
SECTOR15_TRAILER="FFFFFFFFFFFFFF0780BCFFFFFFFFFFFF"
DEFAULT_KEY="FFFFFFFFFFFF"

# Path to pm3 client - adjust if needed
PM3="$HOME/proxmark3/pm3"

# --- Colors ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# --- Functions ---
print_banner() {
    echo -e "${CYAN}"
    echo "╔══════════════════════════════════════════╗"
    echo "║     Lockly RFID Card Writer v1.2         ║"
    echo "║     MIFARE Classic 1K Key Provisioner    ║"
    echo "╚══════════════════════════════════════════╝"
    echo -e "${NC}"
    echo "Sector 0 Key A: ${LOCKLY_KEY_A}"
    echo ""
}

check_pm3() {
    if ! command -v $PM3 &> /dev/null && [ ! -x "$PM3" ]; then
        echo -e "${RED}[ERROR] Cannot find pm3 client at: ${PM3}${NC}"
        echo "Edit the PM3 variable in this script or add pm3 to your PATH."
        exit 1
    fi
}

run_pm3_cmd() {
    local cmd="$1"
    $PM3 -c "$cmd" 2>&1
}

wait_for_card() {
    echo -e "${YELLOW}[*] Place a MIFARE Classic 1K card on the antenna...${NC}"
    echo "    Press ENTER when ready (or 'q' to quit)"
    read -r input
    if [[ "$input" == "q" || "$input" == "Q" ]]; then
        return 1
    fi
    return 0
}

detect_and_check_card() {
    # Uses 'hf mf info' for fast detection + state check in one command.
    # Returns:
    #   0 = card detected, needs programming (blank, default Sector 0 Key A)
    #   1 = no card or not MIFARE Classic
    #   2 = card already has non-default Sector 0 Key A (already programmed or Lockly original)
    echo -e "${CYAN}[*] Reading card info...${NC}"
    local output
    output=$(run_pm3_cmd "hf mf info")

    # Check if a card was detected at all — look for UID line
    if ! echo "$output" | grep -qP '\[\+\]\s+UID:'; then
        echo -e "${RED}[!] No MIFARE Classic card detected.${NC}"
        return 1
    fi

    # Extract UID
    CURRENT_UID=$(echo "$output" | grep -oP 'UID:\s+\K[0-9A-Fa-f ]+' | tr -d ' ')
    echo -e "${GREEN}[+] Card detected — UID: ${CURRENT_UID}${NC}"

    # Check SAK to confirm it's a MIFARE Classic 1K (SAK 08)
    local sak
    sak=$(echo "$output" | grep -oP 'SAK:\s+\K[0-9A-Fa-f]+')
    if [[ "$sak" != "08" ]]; then
        echo -e "${RED}[!] Not a MIFARE Classic 1K (SAK: ${sak}). Skipping.${NC}"
        return 1
    fi

    # Check if Sector 0 Key A was found with default keys
    # If "Sector 0 key A" line is present → key is still default → needs programming
    # If missing → key has been changed → already programmed (or is an original Lockly card)
    if echo "$output" | grep -qP 'Sector 0 key A'; then
        echo -e "${GREEN}[+] Sector 0 has default Key A — card is ready to program.${NC}"

        # Bonus info from fingerprint
        if echo "$output" | grep -qi 'Fudan'; then
            echo -e "    (Fudan-based chip detected)"
        fi

        return 0
    else
        echo -e "${YELLOW}[!] Sector 0 Key A is already non-default.${NC}"
        echo "    This card is either already programmed or is an original Lockly card."
        echo "    UID: ${CURRENT_UID} — Skipping."
        return 2
    fi
}

write_sector0() {
    echo -e "${CYAN}[*] Writing Lockly Key A to Sector 0 trailer (Block 3)...${NC}"
    local output
    output=$(run_pm3_cmd "hf mf wrbl --blk 3 -k ${DEFAULT_KEY} -d ${SECTOR0_TRAILER}")

    if echo "$output" | grep -qi "auth error"; then
        echo -e "${RED}[!] Failed to write Sector 0 — authentication error!${NC}"
        return 1
    fi

    if echo "$output" | grep -qP 'data:\s+FB'; then
        echo -e "${GREEN}[+] Sector 0 trailer written.${NC}"
        return 0
    fi

    echo -e "${YELLOW}[?] Write completed but could not confirm:${NC}"
    echo "$output"
    return 1
}

write_sector15() {
    echo -e "${CYAN}[*] Writing Sector 15 trailer (Block 63)...${NC}"
    local output
    output=$(run_pm3_cmd "hf mf wrbl --blk 63 -k ${DEFAULT_KEY} -d ${SECTOR15_TRAILER}")

    if echo "$output" | grep -qi "auth error"; then
        echo -e "${RED}[!] Failed to write Sector 15 — authentication error!${NC}"
        return 1
    fi

    if echo "$output" | grep -qP 'data:\s+FF'; then
        echo -e "${GREEN}[+] Sector 15 trailer written.${NC}"
        return 0
    fi

    echo -e "${YELLOW}[?] Write completed but could not confirm:${NC}"
    echo "$output"
    return 1
}

verify_write() {
    echo -e "${CYAN}[*] Verifying...${NC}"
    local output
    output=$(run_pm3_cmd "hf mf rdbl --blk 3 -k ${LOCKLY_KEY_A}")

    if echo "$output" | grep -qP '^\[=\]\s+3\s+\|'; then
        echo -e "${GREEN}[+] Verified — Lockly key authenticates on Sector 0.${NC}"
        return 0
    fi

    if echo "$output" | grep -qi "auth error"; then
        echo -e "${RED}[!] Verification FAILED — key does not authenticate!${NC}"
        return 1
    fi

    echo -e "${RED}[!] Unexpected verification output:${NC}"
    echo "$output"
    return 1
}

# --- Main ---
print_banner
check_pm3

COUNT=${1:-1}
SUCCESS=0
FAIL=0
SKIP=0

echo "Cards to program: ${COUNT}"
echo ""

for (( i=1; i<=COUNT; i++ )); do
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${CYAN} Card ${i} of ${COUNT}${NC}"
    echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

    if ! wait_for_card; then
        echo ""
        echo "Quitting."
        break
    fi

    # Detect + check state in one shot
    detect_result=0
    detect_and_check_card || detect_result=$?

    if [ $detect_result -eq 1 ]; then
        ((FAIL++))
        continue
    elif [ $detect_result -eq 2 ]; then
        ((SKIP++))
        continue
    fi

    # Write Sector 0
    if ! write_sector0; then
        ((FAIL++))
        continue
    fi

    # Write Sector 15
    if ! write_sector15; then
        ((FAIL++))
        echo -e "${YELLOW}    Sector 0 was written. Card may still work — try enrolling it.${NC}"
        continue
    fi

    # Verify
    if verify_write; then
        ((SUCCESS++))
        echo ""
        echo -e "${GREEN}✓ Card ${CURRENT_UID} ready for Lockly enrollment!${NC}"
    else
        ((FAIL++))
    fi

    echo ""
done

# Summary
echo ""
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${CYAN} Summary${NC}"
echo -e "${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  Programmed: ${SUCCESS}${NC}"
echo -e "${YELLOW}  Skipped:    ${SKIP}${NC}"
echo -e "${RED}  Failed:     ${FAIL}${NC}"
echo ""
