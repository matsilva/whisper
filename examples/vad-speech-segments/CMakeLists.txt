cmake_minimum_required(VERSION 3.5)

if (CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    project(vad_speech_segments LANGUAGES C CXX)
endif()

set(VAD_STANDALONE_BUILD OFF)
if (NOT TARGET whisper)
    set(VAD_STANDALONE_BUILD ON)

    get_filename_component(WHISPER_ROOT "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
    list(APPEND CMAKE_MODULE_PATH "${WHISPER_ROOT}/cmake")

    option(WHISPER_FFMPEG "whisper: support building and linking with ffmpeg libs (avcodec, swresample, ...)" OFF)

    # Variables consumed by the shared CMake logic in src/
    if (NOT DEFINED WHISPER_ROOT_CMAKELISTS)
        file(READ "${WHISPER_ROOT}/CMakeLists.txt" WHISPER_ROOT_CMAKELISTS)
    endif()

    if (NOT DEFINED SOVERSION)
        set(_soversion_marker "set(SOVERSION ")
        string(FIND "${WHISPER_ROOT_CMAKELISTS}" "${_soversion_marker}" _soversion_pos)
        if (NOT _soversion_pos EQUAL -1)
            string(LENGTH "${_soversion_marker}" _soversion_marker_len)
            math(EXPR _soversion_value_pos "${_soversion_pos} + ${_soversion_marker_len}")
            string(SUBSTRING "${WHISPER_ROOT_CMAKELISTS}" ${_soversion_value_pos} 8 _soversion_tail)
            string(REGEX MATCH "^[0-9]+" SOVERSION "${_soversion_tail}")
        endif()
        if (NOT SOVERSION)
            set(SOVERSION 1)
        endif()
    endif()

    if (NOT DEFINED PROJECT_VERSION OR PROJECT_VERSION STREQUAL "")
        set(_version_marker "project(\"whisper.cpp\" VERSION ")
        string(FIND "${WHISPER_ROOT_CMAKELISTS}" "${_version_marker}" _version_pos)
        if (NOT _version_pos EQUAL -1)
            string(LENGTH "${_version_marker}" _version_marker_len)
            math(EXPR _version_value_pos "${_version_pos} + ${_version_marker_len}")
            string(SUBSTRING "${WHISPER_ROOT_CMAKELISTS}" ${_version_value_pos} 16 _version_tail)
            string(REGEX MATCH "^[0-9.]+" PROJECT_VERSION "${_version_tail}")
        endif()
        if (NOT PROJECT_VERSION)
            set(PROJECT_VERSION 0.0.0)
        endif()
    endif()

    find_package(Threads REQUIRED)

    add_subdirectory("${WHISPER_ROOT}/ggml" whisper_ggml)
    add_subdirectory("${WHISPER_ROOT}/src" whisper_src)

    set(COMMON_EXTRA_LIBS "")
    set(COMMON_SOURCES_FFMPEG "")

    if (WHISPER_FFMPEG)
        find_package(FFmpeg REQUIRED)
        include_directories(${FFMPEG_INCLUDE_DIRS})
        add_compile_definitions(WHISPER_FFMPEG)
        list(APPEND COMMON_EXTRA_LIBS ${FFMPEG_LIBRARIES})
        set(COMMON_SOURCES_FFMPEG "../ffmpeg-transcode.cpp")
    endif()

    if (NOT TARGET common)
        set(TARGET common)
        add_library(${TARGET} STATIC
            ../common.h
            ../common.cpp
            ../common-ggml.h
            ../common-ggml.cpp
            ../common-whisper.h
            ../common-whisper.cpp
            ../grammar-parser.h
            ../grammar-parser.cpp
            ${COMMON_SOURCES_FFMPEG}
        )

        include(DefaultTargetOptions)

        target_include_directories(common
            PUBLIC
                "${WHISPER_ROOT}/examples"
                "${WHISPER_ROOT}/include"
        )

        target_link_libraries(common PRIVATE whisper ${COMMON_EXTRA_LIBS} ${CMAKE_DL_LIBS})
        set_target_properties(common PROPERTIES POSITION_INDEPENDENT_CODE ON)
    endif()
endif()

set(TARGET vad-speech-segments)
add_executable(${TARGET} speech.cpp)

include(DefaultTargetOptions)

if (VAD_STANDALONE_BUILD)
    target_include_directories(${TARGET} PRIVATE
        "${WHISPER_ROOT}/examples"
        "${WHISPER_ROOT}/include"
    )
endif()

target_link_libraries(${TARGET} PRIVATE common whisper ${FFMPEG_LIBRARIES} ${CMAKE_THREAD_LIBS_INIT})

install(TARGETS ${TARGET} RUNTIME)
