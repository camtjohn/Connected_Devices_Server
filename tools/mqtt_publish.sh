#!/bin/bash

# Configuration
BROKER_HOST="localhost"
BROKER_PORT=8883
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
CA_FILE="$SCRIPT_DIR/../certs/ca.crt"
CERT_FILE="$SCRIPT_DIR/../certs/jbar_server.crt"
KEY_FILE="$SCRIPT_DIR/../certs/jbar_server.key"

# Check dependencies
if ! command -v mosquitto_pub &> /dev/null; then
    echo "Error: mosquitto_pub not found. Install mosquitto-clients"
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
echo "========================================"
echo "MQTT Publisher (localhost)"
echo "========================================"
echo ""

while true; do
    # Get environment
    read -p "Environment (prod/debug) [debug]: " env_type
    env_type=${env_type:-debug}
    
    # Topic selection
    echo ""
    echo "Available Topics:"
    echo "  [1] weather/<zipcode>"
    echo "  [2] <device_name>"
    echo "  [3] dev_bootup"
    echo "  [4] dev_heartbeat"
    echo "  [5] shared_view"
    echo ""
    read -p "Select topic [1]: " topic_sel
    topic_sel=${topic_sel:-1}
    
    # Get required variables based on topic
    case $topic_sel in
        1)
            read -p "Zipcode (e.g. 60607): " zipcode
            topic="weather/$zipcode"
            msg_types=("current_weather" "forecast_weather")
            ;;
        2)
            read -p "Device name (e.g. dev0): " device_name
            topic="$device_name"
            msg_types=("version")
            ;;
        3)
            read -p "Device name: " device_name
            read -p "Zipcode: " zipcode
            topic="dev_bootup"
            msg_types=("device_config")
            ;;
        4)
            read -p "Device name: " device_name
            topic="dev_heartbeat"
            msg_types=("heartbeat")
            ;;
        5)
            topic="shared_view"
            msg_types=("shared_view_req" "shared_view_updates")
            ;;
        *)
            echo "Invalid selection"
            continue
            ;;
    esac
    
    # Add debug prefix if needed
    if [ "$env_type" = "debug" ]; then
        topic="debug_$topic"
    fi
    
    # Select message type
    if [ ${#msg_types[@]} -eq 1 ]; then
        msg_type="${msg_types[0]}"
    else
        echo ""
        echo "Message Types:"
        for i in "${!msg_types[@]}"; do
            echo "  [$((i+1))] ${msg_types[$i]}"
        done
        read -p "Select message type [1]: " msg_sel
        msg_sel=${msg_sel:-1}
        msg_type="${msg_types[$((msg_sel-1))]}"
    fi
    
    # Build payload based on message type
    payload_file="/tmp/mqtt_payload_$$.bin"
    
    case $msg_type in
        current_weather)
            type=0x01
            read -p "Actual temperature (°F) e.g. 20: " temp
            encoded=$((temp + 50))
            printf "\\x$(printf '%02x' $type)\\x01\\x$(printf '%02x' $encoded)" > "$payload_file"
            ;;
            
        forecast_weather)
            type=0x02
            read -p "Number of days (1-7): " num_days
            # Start with type and placeholder for length
            printf "\\x$(printf '%02x' $type)" > "$payload_file"
            printf "\\x$(printf '%02x' $num_days)" >> "$payload_file"
            
            for ((i=1; i<=num_days; i++)); do
                read -p "Day $i high (°F): " high
                read -p "Day $i precip (%): " precip
                read -p "Day $i moon (%): " moon_pct
                
                if [ $moon_pct -lt 93 ]; then
                    moon_phase=0
                elif [ $moon_pct -lt 100 ]; then
                    moon_phase=1
                else
                    moon_phase=2
                fi
                
                printf "\\x$(printf '%02x' $high)\\x$(printf '%02x' $precip)\\x$(printf '%02x' $moon_phase)" >> "$payload_file"
            done
            
            # Update length byte
            payload_len=$((1 + num_days * 3))
            ;;
            
        version)
            type=0x03
            read -p "Version (0-65535): " ver
            high_byte=$((ver >> 8))
            low_byte=$((ver & 0xFF))
            printf "\\x$(printf '%02x' $type)\\x02\\x$(printf '%02x' $high_byte)\\x$(printf '%02x' $low_byte)" > "$payload_file"
            ;;
            
        device_config)
            type=0x04
            strings=("$device_name" "$zipcode")
            printf "\\x$(printf '%02x' $type)" > "$payload_file"
            
            # Count of strings
            printf "\\x02" >> "$payload_file"
            
            for str in "${strings[@]}"; do
                str_len=${#str}
                printf "\\x$(printf '%02x' $str_len)" >> "$payload_file"
                printf "%s" "$str" >> "$payload_file"
            done
            ;;
            
        heartbeat)
            type=0x05
            name_len=${#device_name}
            printf "\\x$(printf '%02x' $type)\\x$(printf '%02x' $name_len)%s" "$device_name" > "$payload_file"
            ;;
            
        shared_view_req)
            type=0x06
            printf "\\x$(printf '%02x' $type)\\x00" > "$payload_file"
            ;;
            
        shared_view_updates)
            type=0x07
            read -p "Sequence (0-65535): " seq
            read -p "Count of pixel updates: " count
            
            high_byte=$((seq >> 8))
            low_byte=$((seq & 0xFF))
            
            printf "\\x$(printf '%02x' $type)" > "$payload_file"
            # Length placeholder - will be count*3 + 3
            payload_len=$((count * 3 + 3))
            printf "\\x$(printf '%02x' $payload_len)" >> "$payload_file"
            printf "\\x$(printf '%02x' $high_byte)\\x$(printf '%02x' $low_byte)" >> "$payload_file"
            printf "\\x$(printf '%02x' $count)" >> "$payload_file"
            
            for ((i=1; i<=count; i++)); do
                read -p "Update $i: row (0-15): " row
                read -p "Update $i: col (0-15): " col
                read -p "Update $i: color (red/green/blue or 0/1/2): " color_in
                
                case $color_in in
                    red|0) color=0 ;;
                    green|1) color=1 ;;
                    blue|2) color=2 ;;
                    *) echo "Invalid color"; exit 1 ;;
                esac
                
                printf "\\x$(printf '%02x' $row)\\x$(printf '%02x' $col)\\x$(printf '%02x' $color)" >> "$payload_file"
            done
            ;;
            
        *)
            echo "Unsupported message type: $msg_type"
            continue
            ;;
    esac
    
    # Display summary
    echo ""
    echo "Topic: $topic"
    echo "Message type: $msg_type"
    echo "Payload file: $payload_file"
    echo ""
    
    # Publish
    echo "Publishing to broker..."
    mosquitto_pub \
        -h "$BROKER_HOST" \
        -p "$BROKER_PORT" \
        --cafile "$CA_FILE" \
        --cert "$CERT_FILE" \
        --key "$KEY_FILE" \
        -t "$topic" \
        -f "$payload_file"
    
    if [ $? -eq 0 ]; then
        echo "Publish succeeded."
    else
        echo "Publish failed."
    fi
    
    # Cleanup
    rm -f "$payload_file"
    
    # Continue?
    echo ""
    read -p "Send another message? (y/n) [y]: " continue
    continue=${continue:-y}
    if [ "$continue" != "y" ]; then
        break
    fi
    echo ""
done

echo ""
echo "Exiting..."
echo ""
