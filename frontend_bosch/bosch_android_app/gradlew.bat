@echo off
setlocal

set APP_HOME=%~dp0
set WRAPPER_JAR=%APP_HOME%\gradle\wrapper\gradle-wrapper.jar

if not exist "%WRAPPER_JAR%" (
  echo Missing %WRAPPER_JAR%
  echo Open this project in Android Studio; it will generate/download the wrapper jar if needed.
  exit /b 1
)

if "%JAVA_HOME%"=="" (
  set JAVA_CMD=java
) else (
  set JAVA_CMD=%JAVA_HOME%\bin\java
)

%JAVA_CMD% -classpath "%WRAPPER_JAR%" org.gradle.wrapper.GradleWrapperMain %*
