# The old fork/exec path can hang on Windows under Wine.
execute_process(
  COMMAND "${CMAKE_COMMAND}" -E echo child
  RESULT_VARIABLE status
  OUTPUT_VARIABLE output
  OUTPUT_STRIP_TRAILING_WHITESPACE
  TIMEOUT 5
)
if(NOT status STREQUAL "0" OR NOT output STREQUAL "child")
  message(FATAL_ERROR "child status=${status} output=${output}")
endif()
