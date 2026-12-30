#ifndef TRACKER_BRIDGE_H
#define TRACKER_BRIDGE_H

#include <stdint.h>

typedef struct Bridge Bridge;

Bridge *tt_bridge_open(char **error);
Bridge *tt_bridge_open_path(const char *path, char **error);
Bridge *tt_bridge_open_remote(const char *endpoint, char **error);
void tt_bridge_close(Bridge *bridge);
void tt_bridge_string_free(char *value);
char *tt_bridge_check_connection(Bridge *bridge);
char *tt_bridge_refresh_resources(Bridge *bridge);
char *tt_bridge_refresh_totals(Bridge *bridge, const char *start, const char *end, const char *now);
char *tt_bridge_create_task_at(Bridge *bridge, const char *name, const char *occurred_at);
char *tt_bridge_create_task_in_project_at(Bridge *bridge, const char *name, const char *project_id, const char *occurred_at);
char *tt_bridge_move_task_to_project_at(Bridge *bridge, const char *task_id, const char *expected_project_id, const char *project_id, const char *occurred_at);
char *tt_bridge_create_project_at(Bridge *bridge, const char *name, const char *occurred_at);
char *tt_bridge_rename_project_with_expected_name_at(Bridge *bridge, const char *project_id, const char *expected_name, const char *name, const char *occurred_at);
char *tt_bridge_rename_task_with_expected_name_at(Bridge *bridge, const char *task_id, const char *expected_name, const char *name, const char *occurred_at);
char *tt_bridge_archive_task_with_expected_name_at(Bridge *bridge, const char *task_id, const char *expected_name, const char *occurred_at);
char *tt_bridge_unarchive_task_at(Bridge *bridge, const char *task_id, const char *occurred_at);
char *tt_bridge_preview_inactive_tasks_at(Bridge *bridge, uint32_t inactive_days, const char *as_of);
char *tt_bridge_archive_inactive_tasks_at(Bridge *bridge, uint32_t inactive_days, const char *as_of);
char *tt_bridge_start_tracking_if_active_at(Bridge *bridge, const char *task_id, const char *expected_active_id, const char *occurred_at);
char *tt_bridge_stop_tracking_at(Bridge *bridge, const char *worklog_id, const char *occurred_at);
char *tt_bridge_pause_tracking_at(Bridge *bridge, const char *worklog_id, const char *occurred_at);
char *tt_bridge_resume_tracking_at(Bridge *bridge, const char *task_id, const char *occurred_at);
char *tt_bridge_close_worklog_gaps(Bridge *bridge, const char *worklog_id, const char *task_id, const char *start, const char *end);
char *tt_bridge_correct_worklog_at(Bridge *bridge, const char *worklog_id, const char *expected_start, const char *expected_end, const char *replacement_start, const char *replacement_end, const char *occurred_at);
char *tt_bridge_move_candidates(Bridge *bridge, const char *source_task_id, const char *query);
char *tt_bridge_move_candidates_with_projects(Bridge *bridge, const char *source_task_id, const char *query);
char *tt_bridge_search_tasks(Bridge *bridge, const char *query, const char *project);
char *tt_bridge_move_worklog(Bridge *bridge, const char *worklog_id, const char *expected_task_id, const char *expected_start, const char *expected_end, const char *destination_task_id);
char *tt_bridge_split_worklog_at(Bridge *bridge, const char *worklog_id, const char *expected_task_id, const char *expected_start, const char *expected_end, const char *split_at, const char *moved_half, const char *destination_task_id, const char *occurred_at);
char *tt_bridge_delete_worklog(Bridge *bridge, const char *worklog_id, const char *expected_task_id, const char *expected_start, const char *expected_end);
char *tt_bridge_daily_notes(Bridge *bridge, const char *date);
char *tt_bridge_save_daily_note_at(Bridge *bridge, const char *task_id, const char *date, const char *expected_text, const char *text, const char *occurred_at);
char *tt_bridge_history(Bridge *bridge, const char *task_id, const char *cursor);
char *tt_bridge_day_overview(Bridge *bridge, const char *time_zone, const char *now);

/* Pure functions: they take a JSON request and need no open bridge. */
char *tt_bridge_worklog_days(const char *request);
char *tt_bridge_preview_worklog_correction(const char *request);
char *tt_bridge_switch_times(const char *request);
char *tt_bridge_project_totals(const char *request);
char *tt_bridge_read_task_query(const char *request);

#endif
