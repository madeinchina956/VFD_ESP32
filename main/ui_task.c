#include "ui_task.h"

#include <stdbool.h>
#include <stdio.h>

#include "control_source.h"
#include "encoder.h"
#include "buttons.h"
#include "vfd_ui.h"

#include "ui_home.h"
#include "ui_control.h"
#include "ui_measurements.h"
#include "ui_faults.h"
#include "ui_settings.h"

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/semphr.h"

#define HOME_ITEMS      4
#define CONTROL_ITEMS   3
#define SETTINGS_ITEMS  2

#define RPM_MIN         0
#define RPM_MAX         3600
#define RPM_STEP        50

// UI navigation state
static vfd_screen_t current_screen = VFD_SCREEN_HOME;

static int home_selection = 0;
static int control_selection = 0;
static int settings_selection = 0;

static bool editing_speed = false;

// Shared simulated motor state
static ui_motor_state_t motor = {
    .commanded_rpm = 0,
    .forward = true,
    .running = false
};

// Protects motor state between FreeRTOS tasks
static SemaphoreHandle_t state_mutex = NULL;

// Requests a TFT update after a remote command
static bool remote_update_pending = false;


// Limit speed to the supported range
static int clamp_rpm(int rpm)
{
    if (rpm > RPM_MAX)
        return RPM_MAX;

    if (rpm < RPM_MIN)
        return RPM_MIN;

    return rpm;
}


// Obtain a synchronized copy of the motor state
static ui_motor_state_t get_motor_state(void)
{
    xSemaphoreTake(state_mutex, portMAX_DELAY);

    ui_motor_state_t snapshot = motor;

    xSemaphoreGive(state_mutex);

    return snapshot;
}


// Process authenticated HTTP requests
session_state_t ui_remote_request(
    char token[SESSION_TOKEN_SIZE],
    ui_remote_command_t command,
    int value,
    ui_motor_state_t *snapshot)
{
    if (state_mutex == NULL)
        return SESSION_AVAILABLE;

    xSemaphoreTake(state_mutex, portMAX_DELAY);

    // Verify session ownership before modifying state
    session_state_t state = session_verify(
        token,
        command == UI_REMOTE_RELEASE
    );

    if (state == SESSION_AUTHORIZED)
    {
        switch (command)
        {
            case UI_REMOTE_START:
                motor.running = true;
                break;

            case UI_REMOTE_STOP:
            case UI_REMOTE_RELEASE:
                motor.running = false;
                break;

            case UI_REMOTE_SPEED:
                motor.commanded_rpm = clamp_rpm(value);
                break;

            case UI_REMOTE_DIRECTION:
                motor.forward = (value != 0);
                break;

            case UI_REMOTE_READ:
                break;
        }

        // Only request redraws when state changes
        if (command != UI_REMOTE_READ)
            remote_update_pending = true;

        if (snapshot != NULL)
            *snapshot = motor;
    }

    xSemaphoreGive(state_mutex);

    // Log accepted remote commands
    if (state == SESSION_AUTHORIZED)
    {
        switch (command)
        {
            case UI_REMOTE_START:
                printf("REMOTE: START\n");
                break;

            case UI_REMOTE_STOP:
                printf("REMOTE: STOP\n");
                break;

            case UI_REMOTE_SPEED:
                printf("REMOTE: Speed = %d RPM\n", value);
                break;

            case UI_REMOTE_DIRECTION:
                printf(
                    "REMOTE: Direction = %s\n",
                    value ? "FORWARD" : "REVERSE"
                );
                break;

            default:
                break;
        }
    }

    return state;
}


// Wrap menu selection
static int wrap_selection(int value, int total)
{
    if (value >= total)
        return 0;

    if (value < 0)
        return total - 1;

    return value;
}


// Draw Control screen
static void draw_control(void)
{
    ui_motor_state_t state = get_motor_state();

    ui_control_draw(
        control_selection,
        state.commanded_rpm,
        state.forward,
        state.running,
        editing_speed
    );
}


// Return to Home screen
static void return_home(void)
{
    current_screen = VFD_SCREEN_HOME;
    editing_speed = false;

    ui_home_draw(home_selection);
}


// Open selected Home menu
static void open_home_item(void)
{
    switch (home_selection)
    {
        case 0:
            current_screen = VFD_SCREEN_CONTROL;
            control_selection = 0;
            editing_speed = false;
            draw_control();
            break;

        case 1:
            current_screen = VFD_SCREEN_MEASUREMENTS;
            ui_measurements_draw();
            break;

        case 2:
            current_screen = VFD_SCREEN_FAULTS;
            ui_faults_draw();
            break;

        case 3:
            current_screen = VFD_SCREEN_SETTINGS;
            settings_selection = 0;
            ui_settings_draw(settings_selection);
            break;
    }
}


// Rotate Home menu
static void rotate_home(int direction)
{
    int old_item = home_selection;

    home_selection = wrap_selection(
        home_selection + direction,
        HOME_ITEMS
    );

    ui_home_update_selection(
        old_item,
        home_selection
    );
}


// Rotate Control menu
static void rotate_control(int direction)
{
    // Adjust speed only in LOCAL mode
    if (editing_speed && control_selection == 0)
    {
        xSemaphoreTake(state_mutex, portMAX_DELAY);

        bool local = control_source_local_allowed();

        if (local)
        {
            motor.commanded_rpm = clamp_rpm(
                motor.commanded_rpm + direction * RPM_STEP
            );
        }

        ui_motor_state_t state = motor;

        xSemaphoreGive(state_mutex);

        if (local)
        {
            ui_control_update_item(
                0,
                true,
                state.commanded_rpm,
                state.forward,
                state.running,
                editing_speed
            );

            return;
        }
    }

    editing_speed = false;

    int old_item = control_selection;

    control_selection = wrap_selection(
        control_selection + direction,
        CONTROL_ITEMS
    );

    ui_motor_state_t state = get_motor_state();

    ui_control_update_selection(
        old_item,
        control_selection,
        state.commanded_rpm,
        state.forward,
        state.running,
        editing_speed
    );
}


// Press encoder on Control screen
static void press_control(void)
{
    // Back
    if (control_selection == 2)
    {
        return_home();
        return;
    }

    xSemaphoreTake(state_mutex, portMAX_DELAY);

    // Local control is disabled in REMOTE mode
    if (!control_source_local_allowed())
    {
        xSemaphoreGive(state_mutex);

        printf("Control disabled in REMOTE mode\n");
        return;
    }

    switch (control_selection)
    {
        // Speed
        case 0:
            editing_speed = !editing_speed;
            break;

        // Direction
        case 1:
            motor.forward = !motor.forward;
            break;
    }

    ui_motor_state_t state = motor;

    xSemaphoreGive(state_mutex);

    ui_control_update_item(
        control_selection,
        true,
        state.commanded_rpm,
        state.forward,
        state.running,
        editing_speed
    );
}


// Rotate Settings menu
static void rotate_settings(int direction)
{
    int old_item = settings_selection;

    settings_selection = wrap_selection(
        settings_selection + direction,
        SETTINGS_ITEMS
    );

    ui_settings_update_selection(
        old_item,
        settings_selection
    );
}


// Press encoder on Settings screen
static void press_settings(void)
{
    if (settings_selection != 0)
    {
        return_home();
        return;
    }

    xSemaphoreTake(state_mutex, portMAX_DELAY);

    // Stop the simulation when transferring control
    motor.running = false;
    editing_speed = false;

    if (control_source_local_allowed())
    {
        control_source_set(CONTROL_SOURCE_REMOTE);
        printf("Control source: REMOTE\n");
    }
    else
    {
        control_source_set(CONTROL_SOURCE_LOCAL);
        printf("Control source: LOCAL\n");
    }

    xSemaphoreGive(state_mutex);

    ui_settings_update_source(true);
}


// Check physical START and STOP buttons
static void check_motor_buttons(void)
{
    bool start_pressed = start_button_pressed();
    bool stop_pressed = stop_button_pressed();

    if (!start_pressed && !stop_pressed)
        return;

    xSemaphoreTake(state_mutex, portMAX_DELAY);

    // Physical STOP always has priority
    if (stop_pressed)
    {
        motor.running = false;

        printf("STOP button pressed\n");
    }

    // Physical START is only available in LOCAL mode
    else if (start_pressed)
    {
        if (!control_source_local_allowed())
        {
            xSemaphoreGive(state_mutex);

            printf("START disabled in REMOTE mode\n");
            return;
        }

        motor.running = true;

        printf("START button pressed\n");
    }

    bool running = motor.running;

    xSemaphoreGive(state_mutex);

    // Update TFT running status
    if (current_screen == VFD_SCREEN_CONTROL)
    {
        ui_control_update_status(running);
    }
}


// Check remote state changes and expired sessions
static void check_remote_updates(void)
{
    xSemaphoreTake(state_mutex, portMAX_DELAY);

    // Stop simulated operation if remote ownership expires
    if (!control_source_local_allowed() &&
        motor.running &&
        session_get_state() != SESSION_BUSY)
    {
        motor.running = false;
        remote_update_pending = true;
    }

    bool redraw = remote_update_pending;

    remote_update_pending = false;

    xSemaphoreGive(state_mutex);

    // Only the UI task writes to the TFT
    if (redraw &&
        current_screen == VFD_SCREEN_CONTROL)
    {
        editing_speed = false;

        draw_control();
    }
}


// Handle encoder rotation
static void handle_rotation(int direction)
{
    switch (current_screen)
    {
        case VFD_SCREEN_HOME:
            rotate_home(direction);
            break;

        case VFD_SCREEN_CONTROL:
            rotate_control(direction);
            break;

        case VFD_SCREEN_SETTINGS:
            rotate_settings(direction);
            break;

        default:
            break;
    }
}


// Handle encoder push button
static void handle_encoder_press(void)
{
    switch (current_screen)
    {
        case VFD_SCREEN_HOME:
            open_home_item();
            break;

        case VFD_SCREEN_CONTROL:
            press_control();
            break;

        case VFD_SCREEN_SETTINGS:
            press_settings();
            break;

        default:
            return_home();
            break;
    }
}


// Main UI task
static void ui_task(void *arg)
{
    int last_encoder_value = encoder_get_value();

    ui_home_draw(home_selection);

    while (1)
    {
        int current_encoder_value = encoder_get_value();

        // Detect encoder movement
        int encoder_change =
            current_encoder_value - last_encoder_value;

        if (encoder_change != 0)
        {
            int direction =
                (encoder_change > 0) ? 1 : -1;

            int steps =
                (encoder_change > 0)
                ? encoder_change
                : -encoder_change;

            // Process detected encoder steps
            for (int i = 0; i < steps; i++)
            {
                handle_rotation(direction);
            }

            last_encoder_value = current_encoder_value;
        }

        // Encoder push button
        if (encoder_button_pressed())
        {
            handle_encoder_press();
        }

        // Physical motor controls
        check_motor_buttons();

        // Refresh state after remote commands
        check_remote_updates();

        vTaskDelay(1);
    }
}


// Initialize shared state and start UI task
void ui_task_start(void)
{
    if (state_mutex != NULL)
        return;

    state_mutex = xSemaphoreCreateMutex();

    if (state_mutex == NULL)
    {
        printf("Failed to create motor state mutex\n");
        return;
    }

    if (xTaskCreate(
            ui_task,
            "ui_task",
            4096,
            NULL,
            5,
            NULL) != pdPASS)
    {
        printf("Failed to create UI task\n");
    }
}