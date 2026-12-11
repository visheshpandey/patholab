@echo off
rem One-click start: private MySQL on port 3307, then the app. Your data is kept between runs.
rem Needs .env with DB_PORT=3307 and an empty DB_PASSWORD.
setlocal
cd /d "%~dp0"
set "BIN=C:\Program Files\MySQL\MySQL Server 8.0\bin"
set "DATA=%LOCALAPPDATA%\PathoLab\mysql"
set "PING="%BIN%\mysqladmin.exe" --no-defaults -uroot -h127.0.0.1 -P3307 ping"

if not exist "%DATA%\mysql" (
    echo Creating the database folder, first run only...
    if not exist "%LOCALAPPDATA%\PathoLab" mkdir "%LOCALAPPDATA%\PathoLab"
    "%BIN%\mysqld.exe" --no-defaults --initialize-insecure --datadir="%DATA%" || goto :fail
)

%PING% >nul 2>&1
if not errorlevel 1 goto :ready

echo Starting MySQL...
start "PathoLab MySQL" /min "%BIN%\mysqld.exe" --no-defaults --datadir="%DATA%" --port=3307 --bind-address=127.0.0.1 --mysqlx=0 --console
set TRIES=0
:wait
ping -n 2 127.0.0.1 >nul
%PING% >nul 2>&1
if not errorlevel 1 goto :ready
set /a TRIES+=1
if %TRIES% lss 60 goto :wait
echo MySQL did not start.
goto :fail

:ready
rem init_db.py ERASES the database, so run it only when there is no database yet.
set "FOUND="
"%BIN%\mysql.exe" --no-defaults -uroot -h127.0.0.1 -P3307 -N -e "SHOW DATABASES LIKE 'patholab'" > "%TEMP%\patholab_check.txt" || goto :fail
for /f %%D in ('type "%TEMP%\patholab_check.txt"') do set "FOUND=1"
if not defined FOUND (
    venv\Scripts\python.exe init_db.py || goto :fail
)
venv\Scripts\python.exe migrate.py || goto :fail
echo.
echo Open http://127.0.0.1:5000   (close this window to stop the app)
start "" http://127.0.0.1:5000
venv\Scripts\python.exe app.py
goto :eof

:fail
echo Something went wrong, see the messages above.
pause
exit /b 1
