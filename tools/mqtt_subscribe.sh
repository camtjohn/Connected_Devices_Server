#!/bin/bash

# Configuration
BROKER_HOST="localhost"
BROKER_PORT=8883
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CA_FILE="$SCRIPT_DIR/../certs/ca.crt"
CERT_FILE="$SCRIPT_DIR/../certs/jbar_server.crt"
KEY_FILE="$SCRIPT_DIR/../certs/jbar_server.key"

# Check dependencies
if ! command -v mosquitto_sub &> /dev/null; then
    echo "Error: mosquitto_sub not found. Install mosquitto-clients"
    exit 1
fi

# Check cert files exist
for file in "$CA_FILE" "$CERT_FILE" "$KEY_FILE"; do
    if [ ! -f "$file" ]; then
        echo "Error: Missing file $file"
        exit 1
    fi
done

echo ""
echo "**************************************"
echo "*     MQTT SUBSCRIBER                *"
echo "**************************************"
echo ""

# Get environment if not provided
if [ -z "$TOPIC" ]; then
    read -p "Environment (prod/debug) [debug]: " environment
    environment=${environment:-debug}
    debug_mode=$( [ "$environment" = "debug" ] && echo "true" || echo "false" )
    
    # Topic groups
    echo ""
    echo "Available Topic Groups:"
    echo "  [1] Weather Updates"
    echo "  [2] Device Version"
    echo "  [3] Shared View"
    echo "  [4] Device Bootup"
    echo "  [5] Device Heartbeat"
    echo ""
    read -p "Select topic group [1]: " sel
    sel=${sel:-1}
    
    case $sel in
        1|weather)
            read -p "Zipcode (e.g. 60607): " zipcode
            if [ "$debug_mode" = "true" ]; then
                TOPIC="debug_weather/$zipcode"
            else
                TOPIC="weather/$zipcode"
            fi
            ;;
        2|device_specific)
            read -p "Device name (e.g. dev0): " device_name
            if [ "$debug_mode" = "true" ]; then
                TOPIC="debug_$device_name"
            else
                TOPIC="$device_name"
            fi
            ;;
        3|shared_view)
            if [ "$debug_mode" = "true" ]; then
                TOPIC="debug_shared_view"
            else
                TOPIC="shared_view"
            fi
            ;;
        4|bootup)
            if [ "$debug_mode" = "true" ]; then
                TOPIC="debug_dev_bootup"
            else
                TOPIC="dev_bootup"
            fi
            ;;
        5|heartbeat)
            if [ "$debug_mode" = "true" ]; then
                TOPIC="debug_dev_heartbeat"
            else
                TOPIC="dev_heartbeat"
            fi
            ;;
        *)
            echo "Invalid selection"
            exit 1
            ;;
    esac
fi

echo "Subscribing to topic: $TOPIC"
echo "Press Ctrl+C to stop..."
echo ""

# Subscribe and decode messages
mosquitto_sub \
    -h "$BROKER_HOST" \
    -p "$BROKER_PORT" \
    --cafile "$CA_FILE" \
    --cert "$CERT_FILE" \
    --key "$KEY_FILE" \
    -t "$TOPIC" \
    -F "%t %x" | while IFS= read -r line; do
    
    # Parse topic and hex payload
    if [[ $line =~ ^([^[:space:]]+)[[:space:]](.+)$ ]]; then
        topic="${BASH_REMATCH[1]}"
        hex_string="${BASH_REMATCH[2]}"
        
        # Remove spaces from hex string
        hex_string="${hex_string// /}"
        
        # Convert hex to bytes array
        bytes=()
        for ((i=0; i<${#hex_string}; i+=2)); do
            byte_hex="${hex_string:i:2}"
            bytes+=($((16#$byte_hex)))
        done
        
        # Parse message type and length
        msg_type=${bytes[0]}
        msg_length=${bytes[1]}
        
        # Decode based on message type
        decoded=""
        case $msg_type in
            1)  # Current Weather
                if [ ${#bytes[@]} -ge 3 ]; then
                    temp=$((${bytes[2]} - 50))
                    decoded=" temp=$temp"
                fi
                ;;
            2)  # Forecast Weather
                if [ ${#bytes[@]} -ge 3 ]; then
                    num_days=${bytes[2]}
                    decoded=" days=$num_days"
                fi
                ;;
            16) # Version (uint16 big-endian)
                if [ ${#bytes[@]} -ge 4 ]; then
                    version=$(((${bytes[2]} << 8) | ${bytes[3]}))
                    decoded=" version=$version"
                fi
                ;;
            17) # Heartbeat
                if [ ${#bytes[@]} -ge 3 ]; then
                    name_len=${bytes[2]}
                    if [ ${#bytes[@]} -ge $((3 + name_len)) ]; then
                        # Extract device name bytes and convert to string
                        name_bytes=("${bytes[@]:3:$name_len}")
                        device_name=""
                        for byte in "${name_bytes[@]}"; do
                            device_name+=$(printf "\\x$(printf '%02x' $byte)")
                        done
                        device_name=$(echo -e "$device_name")
                        decoded=" device=$device_name"
                    fi
                fi
                ;;
        esac
        
        # Print decoded message
        echo "topic=[$topic]$decoded payload=[${bytes[*]}]"
    else
        echo "$line"
    fi
done
