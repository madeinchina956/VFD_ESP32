#include "session_http.h"
#include "control_source.h"
#include "ui_task.h"

#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <errno.h>

#include "esp_http_server.h"

static httpd_handle_t server = NULL;


// Send JSON response
static esp_err_t send_json(
    httpd_req_t *req,
    const char *status,
    const char *body)
{
    httpd_resp_set_status(req, status);
    httpd_resp_set_type(req, "application/json");

    httpd_resp_set_hdr(
        req,
        "Cache-Control",
        "no-store"
    );

    return httpd_resp_sendstr(req, body);
}


// Return session denial response
static esp_err_t deny_access(
    httpd_req_t *req,
    session_state_t state)
{
    switch (state)
    {
        case SESSION_LOCAL:
            return send_json(
                req,
                "423 Locked",
                "{\"state\":\"local\"}"
            );

        case SESSION_BUSY:
            return send_json(
                req,
                "409 Conflict",
                "{\"state\":\"busy\"}"
            );

        default:
            return send_json(
                req,
                "401 Unauthorized",
                "{\"state\":\"disconnected\"}"
            );
    }
}


// Extract Bearer session token
static bool read_token(
    httpd_req_t *req,
    char token[SESSION_TOKEN_SIZE])
{
    char header[7 + SESSION_TOKEN_SIZE];

    if (httpd_req_get_hdr_value_len(
            req, "Authorization") != sizeof(header) - 1)
    {
        return false;
    }

    if (httpd_req_get_hdr_value_str(
            req,
            "Authorization",
            header,
            sizeof(header)) != ESP_OK)
    {
        return false;
    }

    if (strncmp(header, "Bearer ", 7) != 0)
    {
        return false;
    }

    memcpy(
        token,
        header + 7,
        SESSION_TOKEN_SIZE
    );

    return true;
}


// Extract a parameter from the HTTP query string
static bool get_query_value(
    httpd_req_t *req,
    const char *key,
    char *value,
    size_t value_size)
{
    char query[64];

    if (httpd_req_get_url_query_str(
            req,
            query,
            sizeof(query)) != ESP_OK)
    {
        return false;
    }

    return httpd_query_key_value(
        query,
        key,
        value,
        value_size
    ) == ESP_OK;
}


// GET /api/session
static esp_err_t get_session(httpd_req_t *req)
{
    switch (session_get_state())
    {
        case SESSION_LOCAL:
            return send_json(
                req,
                "200 OK",
                "{\"state\":\"local\"}"
            );

        case SESSION_BUSY:
            return send_json(
                req,
                "200 OK",
                "{\"state\":\"busy\"}"
            );

        default:
            return send_json(
                req,
                "200 OK",
                "{\"state\":\"available\"}"
            );
    }
}


// POST /api/session/acquire
static esp_err_t acquire_session(httpd_req_t *req)
{
    char token[SESSION_TOKEN_SIZE];

    session_state_t state = session_acquire(token);

    if (state != SESSION_AUTHORIZED)
    {
        return deny_access(req, state);
    }

    // New wireless sessions begin with the simulation stopped
    state = ui_remote_request(
        token,
        UI_REMOTE_STOP,
        0,
        NULL
    );

    if (state != SESSION_AUTHORIZED)
    {
        return deny_access(req, state);
    }

    char response[100];

    snprintf(
        response,
        sizeof(response),
        "{\"state\":\"authorized\",\"token\":\"%s\"}",
        token
    );

    return send_json(req, "200 OK", response);
}


// POST /api/session/release
static esp_err_t release_session(httpd_req_t *req)
{
    char token[SESSION_TOKEN_SIZE];

    if (!read_token(req, token))
    {
        return deny_access(req, SESSION_AVAILABLE);
    }

    session_state_t state = ui_remote_request(
        token,
        UI_REMOTE_RELEASE,
        0,
        NULL
    );

    if (state != SESSION_AUTHORIZED)
    {
        return deny_access(req, state);
    }

    return send_json(
        req,
        "200 OK",
        "{\"released\":true}"
    );
}


// GET /api/status
// Returns simulated motor measurements
static esp_err_t get_status(httpd_req_t *req)
{
    char token[SESSION_TOKEN_SIZE];

    if (!read_token(req, token))
    {
        return deny_access(req, SESSION_AVAILABLE);
    }

    ui_motor_state_t motor;

    session_state_t state = ui_remote_request(
        token,
        UI_REMOTE_READ,
        0,
        &motor
    );

    if (state != SESSION_AUTHORIZED)
    {
        return deny_access(req, state);
    }

    // Simulated measurements only
    int actual_rpm =
        motor.running ? motor.commanded_rpm : 0;

    double motor_current =
        motor.running ? 0.20 : 0.0;

    double estimated_torque =
        motor.running ? 0.05 : 0.0;

    double dc_link_voltage = 60.0;

    char response[400];

    snprintf(
        response,
        sizeof(response),

        "{"
        "\"session_authorized\":true,"
        "\"simulated\":true,"
        "\"running\":%s,"
        "\"commanded_rpm\":%d,"
        "\"actual_rpm\":%d,"
        "\"motor_current\":%.2f,"
        "\"dc_link_voltage\":%.2f,"
        "\"estimated_torque\":%.2f,"
        "\"direction\":\"%s\","
        "\"mode\":\"speed\","
        "\"fault_active\":false,"
        "\"fault_code\":0,"
        "\"fault_description\":\"No fault\""
        "}",

        motor.running ? "true" : "false",
        motor.commanded_rpm,
        actual_rpm,
        motor_current,
        dc_link_voltage,
        estimated_torque,
        motor.forward ? "forward" : "reverse"
    );

    return send_json(
        req,
        "200 OK",
        response
    );
}


// Execute an authorized motor command
static esp_err_t run_command(
    httpd_req_t *req,
    ui_remote_command_t command,
    int value)
{
    char token[SESSION_TOKEN_SIZE];

    if (!read_token(req, token))
    {
        return deny_access(req, SESSION_AVAILABLE);
    }

    session_state_t state = ui_remote_request(
        token,
        command,
        value,
        NULL
    );

    if (state != SESSION_AUTHORIZED)
    {
        return deny_access(req, state);
    }

    return send_json(
        req,
        "200 OK",
        "{\"ok\":true}"
    );
}


// POST /api/command/start
static esp_err_t command_start(httpd_req_t *req)
{
    return run_command(
        req,
        UI_REMOTE_START,
        0
    );
}


// POST /api/command/stop
static esp_err_t command_stop(httpd_req_t *req)
{
    return run_command(
        req,
        UI_REMOTE_STOP,
        0
    );
}


// POST /api/command/speed?rpm=1500
static esp_err_t command_speed(httpd_req_t *req)
{
    char rpm_text[16];

    if (!get_query_value(
            req,
            "rpm",
            rpm_text,
            sizeof(rpm_text)))
    {
        return send_json(
            req,
            "400 Bad Request",
            "{\"error\":\"Missing RPM\"}"
        );
    }

    // Convert and validate requested RPM
    char *end;
    errno = 0;

    long rpm = strtol(rpm_text, &end, 10);

    if (errno != 0 ||
        end == rpm_text ||
        *end != '\0' ||
        rpm < 0 ||
        rpm > 3600)
    {
        return send_json(
            req,
            "400 Bad Request",
            "{\"error\":\"RPM must be between 0 and 3600\"}"
        );
    }

    return run_command(
        req,
        UI_REMOTE_SPEED,
        (int)rpm
    );
}


// POST /api/command/direction?value=forward
static esp_err_t command_direction(httpd_req_t *req)
{
    char direction[16];

    if (!get_query_value(
            req,
            "value",
            direction,
            sizeof(direction)))
    {
        return send_json(
            req,
            "400 Bad Request",
            "{\"error\":\"Missing direction\"}"
        );
    }

    if (strcmp(direction, "forward") == 0)
    {
        return run_command(
            req,
            UI_REMOTE_DIRECTION,
            1
        );
    }

    if (strcmp(direction, "reverse") == 0)
    {
        return run_command(
            req,
            UI_REMOTE_DIRECTION,
            0
        );
    }

    return send_json(
        req,
        "400 Bad Request",
        "{\"error\":\"Invalid direction\"}"
    );
}


// Register HTTP endpoints
esp_err_t session_http_start(void)
{
    if (server != NULL)
    {
        return ESP_OK;
    }

    // Session and motor command endpoints
    const httpd_uri_t routes[] = {
        {
            .uri = "/api/session",
            .method = HTTP_GET,
            .handler = get_session
        },
        {
            .uri = "/api/session/acquire",
            .method = HTTP_POST,
            .handler = acquire_session
        },
        {
            .uri = "/api/session/release",
            .method = HTTP_POST,
            .handler = release_session
        },
        {
            .uri = "/api/status",
            .method = HTTP_GET,
            .handler = get_status
        },
        {
            .uri = "/api/command/start",
            .method = HTTP_POST,
            .handler = command_start
        },
        {
            .uri = "/api/command/stop",
            .method = HTTP_POST,
            .handler = command_stop
        },
        {
            .uri = "/api/command/speed",
            .method = HTTP_POST,
            .handler = command_speed
        },
        {
            .uri = "/api/command/direction",
            .method = HTTP_POST,
            .handler = command_direction
        }
    };

    const size_t route_count =
        sizeof(routes) / sizeof(routes[0]);

    // Configure HTTP server
    httpd_config_t config = HTTPD_DEFAULT_CONFIG();

    config.max_uri_handlers = route_count;

    esp_err_t result = httpd_start(
        &server,
        &config
    );

    if (result != ESP_OK)
    {
        server = NULL;
        return result;
    }

    // Register all endpoints
    for (size_t i = 0; i < route_count; i++)
    {
        result = httpd_register_uri_handler(
            server,
            &routes[i]
        );

        if (result != ESP_OK)
        {
            httpd_stop(server);
            server = NULL;

            return result;
        }

        printf(
            "Registered HTTP endpoint: %s\n",
            routes[i].uri
        );
    }

    printf("HTTP server initialized\n");

    return ESP_OK;
}