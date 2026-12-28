#ifndef _JAVASOFT_JNI_MD_H_
#define _JAVASOFT_JNI_MD_H_

#include <stdint.h>

#ifndef JNIEXPORT
#define JNIEXPORT __attribute__((visibility("default")))
#endif
#ifndef JNIIMPORT
#define JNIIMPORT
#endif
#ifndef JNICALL
#define JNICALL
#endif

typedef int32_t jint;
typedef int64_t jlong;
typedef signed char jbyte;

#endif /* _JAVASOFT_JNI_MD_H_ */
