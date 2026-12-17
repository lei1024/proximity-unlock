package io.github.lei1024.proximitybeacon;

// Shizuku UserService（以 shell 身份运行的独立进程）的接口
interface IKeeper {
    void destroy() = 16777114;      // Shizuku 约定的销毁方法
    void exit() = 1;
    void setEnabled(boolean enabled) = 2;
    boolean isAdvertising() = 3;
    String runShell(String command) = 4;
}
