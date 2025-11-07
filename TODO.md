# IDEAS
- I want to add `bash` keyword that will execute the following command in "". If after "" is `close` keyword, the new created terminal will be closed
- Open tui with some `zflow tui` command where you can see registered tasks and if the event is `interval` you can see how much time is left until the task is called.

# TODO
- Add tasks that can be without an event
- Add sendNotification builtin function
- Implement `break` and `continue` for looops
- Add global scope to tasks

# IN PROGRESS

# DONE
- Add `terminal` keyword that executes bash string
- Add `zflow tui <path.zflow>` command that will show a list of all tasks for the file
- Implement loops
- Implement `interval` event and parse time span parameter
- Parse and register tasks
- Use stdout for "Usage" messages
- Show runtime errors
- Show parse errors
- Store `start` and `end` indexes alongside token enum
- Read the whole file into memory instead of chunks
- Tokenize simple `.zflow` file
- Read a file path from cmd argument and print it to stdout
