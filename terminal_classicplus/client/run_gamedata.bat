@echo off
rem Runs one build_gamedata python script with the pipeline environment (calls path_config.bat directly, no R: mount).
rem usage: run_gamedata.bat <script.py> [args...]
call "E:\ryzomcore_next\.nel\path_config.bat"
set "RC_TOOLS_DIRS=%RC_TOOLS_DIRS_RELEASE%"
set "PATH=%RC_PATH%;%RC_TOOLS_DIRS%;%RC_EXTERNAL_BIN_DIRS%;%RC_PYTHON3_DIR%;%PATH%"
set "QT_PLUGIN_PATH=%RC_QT_PLUGIN_DIR%"
cd /d "%RC_CODE_DIR%\nel\tools\build_gamedata"
python %*
exit /b %errorlevel%
