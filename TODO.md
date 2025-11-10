# IDEAS
- If I want a task to have parent environement, then I need synchronization for global scope. I need global scope mutex. Global scope mutex or mutexes for each variable in global scope? Interpreter executes everything in global scope and registers tasks. If no other variables are defined during task execution, I just can add mutex for each defined variable. What about functions?
IntervalTask -> create new Interpreter
- I want to add `bash` keyword that will execute the following command in "". If after "" is `close` keyword, the new created terminal will be closed
- Open tui with some `zflow tui` command where you can see registered tasks and if the event is `interval` you can see how much time is left until the task is called.

# TODO
- Add `return` statement
- Add type checking
- Add syntax for deleting task from source code. For example `delete` keyword at the end of the task
- Add "Will be executed at". Cell example: "17:35 (1h11m3s left)"
- Move `time` task to standard library, like this: `std.event.time(timestep)`
- Add `time` keyword. Like `interval` but for `timestep`
- Add `timestep` type
- In `tui` mode, stream `stdout` into a section under "Tasks" table
- Move `interval` task to standard library, like this: `std.event.interval(timespan)`
- Add syntax for importing standard library, for example: `const std = @import("std");`
- Add sendNotification builtin function
- Implement `break` and `continue` for looops

# IN PROGRESS
- Add global scope to tasks

# DONE
- Show error when shadowing function name with function's parameter
- Rename `Environment` -> `Env`
- Add functions
- Rename `Any` -> `Value`
- Move `Loc` out of `Tokenizer.Token`
- Allow task without an event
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
