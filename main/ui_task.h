#ifndef UI_TASK_H
#define UI_TASK_H

#include <stdbool.h>
#include "control_source.h"

// Shared simulated motor state
typedef struct
{
    int commanded_rpm;
    bool forward;
    bool running;
} ui_motor_state_t;

// Commands available through HTTP
typedef enum
{
    UI_REMOTE_READ,
    UI_REMOTE_START,
    UI_REMOTE_STOP,
    UI_REMOTE_SPEED,
    UI_REMOTE_DIRECTION,
    UI_REMOTE_RELEASE
} ui_remote_command_t;

// Execute an authorized remote command
session_state_t ui_remote_request(
    char token[SESSION_TOKEN_SIZE],
    ui_remote_command_t command,
    int value,
    ui_motor_state_t *snapshot
);

// Start the UI task
void ui_task_start(void);

#endif