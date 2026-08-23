# MakerGuard 错误分类合同 V1

## 分类集合

规则只能选择以下主分类：

1. HOST_ENV：操作系统、Shell、PATH 和工具版本。
2. SHELL_PARSE：引号、变量、管道、重定向和多层解析。
3. ENCODING：UTF-8、GBK、换行、stdin/stdout 和中文路径。
4. GIT_IDENTITY：仓库、分支、worktree、owner、权限和基线。
5. DEPENDENCY：依赖目录、lockfile、本地与全局依赖。
6. FILE_IDENTITY：字节、SHA-256、Git blob、归档和规范化路径。
7. TEST_ENV：测试工具、权限、缓存、并发和验证器环境。
8. PRODUCT_DEFECT：有业务复现和代码证据的产品缺陷。
9. SERVER_CAPACITY：磁盘、内存、CPU、容器和容量门禁。
10. DEPLOYMENT_CONTRACT：候选、环境、迁移、备份、回滚和发布指针。
11. AUTHORIZATION：权限、owner、mode、过期、重放和候选不匹配。
12. OBSERVABILITY：阶段不明、通用错误码、日志缺失和验证器误报。

无法安全选择主分类时，不得伪造一个最接近的类别。记录 reasonCode 为
UNCLASSIFIED，并将 disposition 设为 HOLD。

## 分类优先级

依次排除：

1. AUTHORIZATION 与隐私边界；
2. HOST_ENV、SHELL_PARSE、ENCODING；
3. GIT_IDENTITY、DEPENDENCY、FILE_IDENTITY；
4. TEST_ENV、OBSERVABILITY；
5. SERVER_CAPACITY、DEPLOYMENT_CONTRACT；
6. PRODUCT_DEFECT。

PRODUCT_DEFECT 必须有可重复现象、环境前置条件成立、以及与代码或业务数据直接相关的
证据。仅凭退出码、异常文本或 Agent 推测不得使用该分类。

## 规则合同

每条规则必须包含：

- schemaVersion、id、version、priority、title；
- signals、preconditions；
- classification、confidence、defaultDisposition；
- userExplanation；
- safeActions、forbiddenActions；
- verification、rollback、escalation；
- fingerprintFields。

signals 和 preconditions 使用结构化谓词，不存放原始日志。规则 id 和 version 共同标识
规则语义；更改信号、分类、处置或禁止动作时必须增加版本。

## 置信度

- DETERMINISTIC：完全由确定性事实满足。
- HIGH：多个独立事实一致，且没有反证。
- MEDIUM：存在主要证据，但仍有未验证前置条件。
- LOW：只能生成调查建议，不得触发代码修改。

LOW 不能进入 EXECUTE。冲突规则不能靠最高分自动裁决；先应用分类优先级，再检查
forbiddenActions。无法消除冲突时进入 HOLD。

## 错误指纹

指纹只使用白名单结构化字段，例如规则 id、工具版本、退出码、错误码、文件身份摘要和
前置状态摘要。不得包含用户消息、原始输出、密钥或绝对私密路径。

没有新证据且指纹不变时，自动重试次数为零。

## 解释合同

userExplanation 必须使用大白话回答：

1. 已确认发生了什么；
2. 为什么目前这样分类；
3. 不能据此断言什么；
4. 最安全的下一步；
5. 哪些检查尚未完成。

不得把推断写成已验证事实，也不得通过建议重装、清理或改业务代码来掩盖证据不足。
