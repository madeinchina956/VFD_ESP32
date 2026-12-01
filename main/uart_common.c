#include "uart_common.h"
#include "board_pins.h"

#include <stdio.h>
#include <stdint.h>
#include <string.h>

#include "driver/uart.h"
#include "esp_err.h"

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"

// UART1 configuration
#define UART_PORT       UART_NUM_1
#define UART_TX_PIN     DSPIC_UART_TX
#define UART_RX_PIN     DSPIC_UART_RX

#define UART_BAUD_RATE  115200
#define TEST_MESSAGES   100
#define RX_TIMEOUT_MS   250

// Receive the expected number of bytes
static int receive_message(
    uint8_t *buffer,
    int expected_length)
{
    int received = 0;

    TickType_t start = xTaskGetTickCount();
    TickType_t timeout = pdMS_TO_TICKS(RX_TIMEOUT_MS);

    while (received < expected_length)
    {
        TickType_t elapsed = xTaskGetTickCount() - start;

        if (elapsed >= timeout)
            break;

        int count = uart_read_bytes(
            UART_PORT,
            buffer + received,
            expected_length - received,
            timeout - elapsed
        );

        if (count <= 0)
            break;

        received += count;
    }

    return received;
}

// Perform UART loopback validation
void uart_loopback_test(void)
{
    const uart_config_t uart_config = {
        .baud_rate = UART_BAUD_RATE,
        .data_bits = UART_DATA_8_BITS,
        .parity = UART_PARITY_DISABLE,
        .stop_bits = UART_STOP_BITS_1,
        .flow_ctrl = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT
    };

    // Initialize UART driver
    ESP_ERROR_CHECK(uart_driver_install(
        UART_PORT,
        1024,
        1024,
        0,
        NULL,
        0
    ));

    ESP_ERROR_CHECK(uart_param_config(
        UART_PORT,
        &uart_config
    ));

    // Assign TX and RX pins
    ESP_ERROR_CHECK(uart_set_pin(
        UART_PORT,
        UART_TX_PIN,
        UART_RX_PIN,
        UART_PIN_NO_CHANGE,
        UART_PIN_NO_CHANGE
    ));

    int transmitted = 0;
    int passed = 0;

    char message[64];
    uint8_t received[64];

    printf("\n========== UART VALIDATION ==========\n");
    printf("Baud rate: %d\n", UART_BAUD_RATE);
    printf("TX GPIO: %d\n", UART_TX_PIN);
    printf("RX GPIO: %d\n", UART_RX_PIN);
    printf("Connect loopback jumper now.\n");

    // Allow time to connect the jumper after boot
    for (int seconds = 15; seconds > 0; seconds--)
    {
        printf("Starting test in %d seconds...\n", seconds);
        vTaskDelay(pdMS_TO_TICKS(1000));
    }

    printf("\nBeginning 100-message test...\n\n");

    for (int i = 1; i <= TEST_MESSAGES; i++)
    {
        // Generate a uniquely numbered message
        int length = snprintf(
            message,
            sizeof(message),
            "VFD UART TEST %03d\r\n",
            i
        );

        // Clear previous received data
        ESP_ERROR_CHECK(uart_flush_input(UART_PORT));

        // Transmit message
        int written = uart_write_bytes(
            UART_PORT,
            message,
            length
        );

        if (written != length ||
            uart_wait_tx_done(
                UART_PORT,
                pdMS_TO_TICKS(100)
            ) != ESP_OK)
        {
            printf("Message %03d: TX ERROR\n", i);
            continue;
        }

        transmitted++;

        // Receive loopback message
        int received_length = receive_message(
            received,
            length
        );

        // Compare transmitted and received data
        if (received_length == length &&
            memcmp(message, received, length) == 0)
        {
            passed++;

            printf("Message %03d: PASS\n", i);
        }
        else
        {
            printf(
                "Message %03d: FAIL (%d/%d bytes)\n",
                i,
                received_length,
                length
            );
        }

        vTaskDelay(pdMS_TO_TICKS(20));
    }

    int failed = TEST_MESSAGES - passed;

    double success_rate =
        (100.0 * passed) / TEST_MESSAGES;

    // Display numerical validation results
    printf("\n========== TEST RESULTS ==========\n");
    printf("Baud rate: %d\n", UART_BAUD_RATE);
    printf("Attempts: %d\n", TEST_MESSAGES);
    printf("Messages transmitted: %d\n", transmitted);
    printf("Messages received correctly: %d\n", passed);
    printf("Failed trials: %d\n", failed);
    printf("Success rate: %.2f%%\n", success_rate);

    printf(
        "Overall result: %s\n",
        passed == TEST_MESSAGES ? "PASS" : "FAIL"
    );

    printf("==================================\n");

    // Release UART driver after testing
    ESP_ERROR_CHECK(uart_driver_delete(UART_PORT));

    printf("Test complete. Remove loopback jumper.\n");
}